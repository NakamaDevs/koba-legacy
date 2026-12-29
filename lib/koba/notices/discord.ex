defmodule Koba.Notices.Discord do
  @moduledoc """
  Sends a question and a failed run to the Discord thread of its project, through Oshaberi. The owner
  permits this for each repository. See `docs/specs/k49-notifications-and-discord.md`.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Api.Answer
  alias Koba.{Config, Notices, Repo, Workspace}
  alias Koba.Notices.{Message, Notice, Project}
  alias Koba.Tasks.Publisher
  alias Koba.Work.Question

  # Several stops in this time are one message.
  @wait 60
  @tries 5
  # Discord takes 2,000 characters.
  @longest 1_900

  ## The setting

  def on?(repository) do
    name = String.downcase(repository)
    Repo.exists?(from(p in Project, where: p.repository == ^name))
  end

  @doc "Only the owner calls this, on the page. It permits all messages of the repository."
  def turn(repository, true) do
    project = %Project{repository: String.downcase(repository), changed_at: now()}
    Repo.insert!(project, on_conflict: :nothing)
    Notices.broadcast()
  end

  def turn(repository, false) do
    name = String.downcase(repository)
    Repo.delete_all(from(p in Project, where: p.repository == ^name))

    Repo.update_all(from(n in Notice, where: fragment("lower(?)", n.repository) == ^name),
      set: [discord: false]
    )

    Notices.broadcast()
  end

  @doc "Each repository of `koba.json`, with its place in Discord. The ones that are on or have a thread are first."
  def projects do
    config = Workspace.config()
    on = MapSet.new(Repo.all(from(p in Project, select: p.repository)))

    for %{"repository" => name} <- config["repositories"] do
      %{
        repository: name,
        on?: String.downcase(name) in on,
        place: place(config, name),
        private?: not Workspace.public?(name)
      }
    end
    |> Enum.sort_by(&{not &1.on?, not match?({:thread, _}, &1.place), &1.repository})
  end

  @doc "`{:thread, name}` with the name in `koba.json`, `:feed`, or nil."
  def place(config, repository) do
    threads = get_in(config, ["discord", "threads"]) || %{}
    own = repository |> String.split("/") |> List.last()
    projects = Enum.map(Config.linear_projects(config, repository), & &1["name"])
    names = Map.new(threads, fn {name, _} -> {String.downcase(name), name} end)

    cond do
      name = Enum.find_value([own | projects], &names[String.downcase(&1)]) -> {:thread, name}
      get_in(config, ["discord", "feed"]) -> :feed
      true -> nil
    end
  end

  defp thread(config, repository) do
    case place(config, repository) do
      {:thread, name} -> config["discord"]["threads"][name]
      :feed -> config["discord"]["feed"]
      nil -> nil
    end
  end

  @doc "The address of the thread of a message, or nil."
  def link(%{thread: nil}), do: nil

  def link(message) do
    config = Workspace.config()
    if config["discord"], do: Publisher.link(config, message.thread)
  end

  ## The messages

  @doc "Writes the messages that are due, and sends them. The options are the ones of `Publisher.deliver/5`."
  def work(now, options \\ []) do
    config = Workspace.config()
    write(config, now)

    due = from(m in Message, where: m.state == "waiting" and m.next_at <= ^now, order_by: m.id)
    for message <- Repo.all(due), do: send_one(config, message, now, options)

    # An answer to a message that arrived now.
    if write_answers(now) > 0, do: work(now, options), else: :ok
  end

  @doc "The owner wants another try."
  def again(id) do
    message = Repo.get(Message, id)

    cond do
      message == nil or message.state != "failed" ->
        :ok

      # The same key, because the first message can be in the thread.
      message.unsure ->
        change(message, state: "waiting", tries: 0, next_at: now())

      # Nothing arrived, so Koba writes it again. The thread in koba.json can be another one now.
      true ->
        Repo.delete!(message)
    end

    Notices.broadcast()
  end

  defp write(config, now) do
    waiting =
      Repo.all(
        from(n in Notice,
          where: n.discord and n.state != "done" and is_nil(n.message_id),
          order_by: n.id
        )
      )

    due = DateTime.add(now, -@wait)

    for {thread, notices} <- Enum.group_by(waiting, &thread(config, &1.repository)),
        Enum.any?(notices, &(DateTime.compare(&1.last_at, due) != :gt)),
        do: insert("stop", :message_id, thread, notices, &stop(config, &1), "\n\n", now)

    write_answers(now)
  end

  # Gives the number of the new messages.
  defp write_answers(now) do
    settled =
      Repo.all(
        from(n in Notice,
          join: m in assoc(n, :message),
          where:
            n.discord and not is_nil(n.settled_at) and is_nil(n.answer_id) and
              m.state == "delivered",
          order_by: n.id,
          select: {m.thread, n}
        )
      )

    groups = Enum.group_by(settled, &elem(&1, 0), &elem(&1, 1))

    for {thread, notices} <- groups,
        do: insert("answer", :answer_id, thread, notices, &answer/1, "\n", now)

    map_size(groups)
  end

  # What does not fit goes into the next message.
  defp insert(_kind, _field, _thread, [], _text, _between, _now), do: :ok

  defp insert(kind, field, thread, notices, text, between, now) do
    texts = Enum.map(notices, &{&1.id, text.(&1)})

    {taken, _size} =
      Enum.reduce_while(texts, {[], 0}, fn {_, text} = item, {taken, size} ->
        size = size + String.length(text) + String.length(between)

        if taken == [] or size <= @longest,
          do: {:cont, {[item | taken], size}},
          else: {:halt, {taken, size}}
      end)

    taken = Enum.reverse(taken)
    ids = Enum.map(taken, &elem(&1, 0))

    {:ok, _} =
      Repo.transaction(fn ->
        message =
          Repo.insert!(%Message{
            kind: kind,
            thread: thread,
            text: Enum.map_join(taken, between, &elem(&1, 1)),
            key: key(),
            state: if(thread, do: "waiting", else: "failed"),
            error: if(!thread, do: "koba.json has no thread for this repository, and no feed"),
            next_at: now
          })

        Repo.update_all(from(n in Notice, where: n.id in ^ids), set: [{field, message.id}])
      end)

    Notices.broadcast()
    left = Enum.reject(notices, &(&1.id in ids))
    insert(kind, field, thread, left, text, between, now)
  end

  defp send_one(config, message, now, options) do
    notices =
      Repo.all(
        from(n in Notice, where: n.message_id == ^message.id or n.answer_id == ^message.id)
      )

    cond do
      # The owner turned one of them off. The other ones get a new message.
      Enum.any?(notices, &(not &1.discord)) or notices == [] ->
        change(message, state: "dropped")

        if message.kind == "stop" and not message.unsure do
          Repo.update_all(from(n in Notice, where: n.message_id == ^message.id and n.discord),
            set: [message_id: nil]
          )
        end

      message.kind == "stop" and not message.unsure and Enum.all?(notices, &(&1.state == "done")) ->
        change(message, state: "dropped")

      true ->
        # Koba can end in the middle, and then the message can be in the thread.
        change(message, unsure: true)
        result = Publisher.deliver(config, message.thread, message.text, message.key, options)
        result(message, result, now)
    end

    Notices.broadcast()
  end

  defp result(message, {:ok, _link}, _now),
    do: change(message, state: "delivered", delivered_at: now(), unsure: false, error: nil)

  defp result(message, {:error, reason, text}, now) do
    tries = message.tries + 1

    change(message,
      tries: tries,
      state: if(tries < @tries, do: "waiting", else: "failed"),
      next_at: DateTime.add(now, 2 ** (tries - 1), :minute),
      error: text,
      unsure: message.unsure or reason == :unsure,
      # Oshaberi keeps the end of a key, so another try needs a new one.
      key: if(reason == :refused, do: key(), else: message.key)
    )
  end

  # `message` is the row from before, so each field goes to the database.
  defp change(message, fields),
    do: Repo.update_all(from(m in Message, where: m.id == ^message.id), set: fields)

  defp key, do: "koba-notice-" <> Ecto.UUID.generate()

  ## The words

  defp stop(config, notice) do
    if private?(notice) do
      [
        "**#{plain(number(notice))}** " <>
          if(notice.kind == "failed", do: "stopped with an error.", else: "needs your answer.")
      ]
    else
      [
        "**#{ticket(notice)}: #{plain(String.slice(notice.title, 0, 200))}**",
        with_question(notice)
      ]
    end
    |> Kernel.++(links(config["discord"]["page"], notice))
    |> Enum.join("\n")
  end

  # The addresses have no name, so a private ticket can have them. In angle brackets, Discord shows no
  # preview.
  defp links(nil, _notice), do: []

  defp links(page, notice) do
    ["Ticket: <#{page}#{Notices.path(notice)}>"] ++
      if(notice.rex, do: ["Rex: <#{page}#{Notices.path(notice, :rex)}>"], else: [])
  end

  defp with_question(%{kind: "question"} = notice) do
    first =
      Repo.one(
        from(q in Question,
          where: q.run_id == ^notice.run_id and q.state == "open",
          order_by: [q.line, q.position],
          limit: 1
        )
      )

    if first do
      text = String.trim_trailing(notice.text, ".") <> ": " <> plain(first.parts["question"])
      # Part 2 of #104: how the owner answers in the thread. An approval has no such line.
      line = Koba.Notices.Replies.line(Workspace.config(), first)
      if line, do: text <> "\n" <> line, else: text
    else
      notice.text
    end
  end

  defp with_question(notice), do: notice.text

  defp answer(notice) do
    name = if private?(notice), do: plain(number(notice)), else: ticket(notice)

    "**#{name}** " <>
      if(notice.kind == "failed", do: "goes on.", else: "does not need your answer now.")
  end

  defp ticket(notice), do: plain("#{notice.repository} #{number(notice)}")

  defp number(%{number: number}),
    do: if(number =~ ~r/\A\d+\z/, do: "#" <> number, else: number)

  # A ticket of Linear is private, also when the code is public.
  defp private?(notice),
    do: not (notice.number =~ ~r/\A\d+\z/ and Workspace.public?(notice.repository))

  # An agent or a stranger can write a title, so nothing in it is a mention or a format.
  defp plain(text) do
    text
    |> Answer.clean()
    |> String.replace(~r/[\x00-\x1f\x7f]+/, " ")
    |> String.replace(~r/[\\*_~`|<>\[\]]/, "\\\\\\0")
    |> String.replace("@", "@\u200B")
  end

  defp now, do: DateTime.utc_now(:second)
end
