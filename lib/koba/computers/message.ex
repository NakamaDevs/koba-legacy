defmodule Koba.Computers.Message do
  @moduledoc """
  The fixed list of the messages between the server and a computer, for both sides. A message with
  another name, another field, or a wrong value is refused as a whole. See decisions 18 to 20 and 26 of
  `docs/specs/k34-many-computers.md`.

  The reason never repeats a part of the message, and no function here makes an atom from it.
  """

  # The last six are for a step on a computer, part 2. See `Koba.Computers.Steps`.
  @reasons ~w(unknown_message wrong_message unknown_folder file_error read_failed
    forbidden_action busy unknown_step no_session no_program worktree_failed)
  # What a computer can forbid in its own file. No message of the server changes this.
  @actions ~w(push merge release deploy)
  @step_states ~w(working ended)
  @result_states ~w(done failed stopped lost)
  @clone ~w(folder repository branch changes last_commit_at worktrees worktrees_outside)
  @worktree ~w(folder branch changes last_commit_at)
  # The most clones of a computer, and the most worktrees of a clone.
  @most 2_000

  @doc "The most bytes of a message from the server."
  def longest_from_server, do: 16_000

  @doc "The most bytes of a message from a computer."
  def longest_from_computer, do: 1_000_000

  @doc "If one message can have all these clones, so that single ones cannot add up to more."
  def fits?(clones),
    do: length(clones) <= @most and byte_size(Jason.encode!(clones)) <= longest_from_computer()

  @doc "Checks a message on the computer. An error has the identifier only when it is a good one."
  def from_server("read", %{"id" => id} = fields) when map_size(fields) == 1,
    do: if(id?(id), do: {:ok, {:read, id}}, else: wrong(nil))

  def from_server("read_folder", %{"id" => id, "folder" => folder} = fields)
      when map_size(fields) == 2 do
    cond do
      not id?(id) -> wrong(nil)
      # The computer looks for this name in its own list, so an absolute path is only unknown there.
      not text?(folder, 1_000) -> wrong(id)
      true -> {:ok, {:read_folder, id, folder}}
    end
  end

  def from_server("replaced", fields) when fields == %{}, do: {:ok, :replaced}

  # Part 2. No field is a command: the computer finds the program of the step in its own clone.
  def from_server("start_step", %{"id" => id} = fields) when map_size(fields) == 6 do
    %{"folder" => folder, "ticket" => ticket, "branch" => branch, "step" => step, "text" => text} =
      Map.merge(
        %{"folder" => nil, "ticket" => nil, "branch" => nil, "step" => nil, "text" => 0},
        fields
      )

    cond do
      not id?(id) ->
        wrong(nil)

      folder?(folder) and ticket?(ticket) and branch?(branch) and step?(step) and
          (text == nil or (is_binary(text) and byte_size(text) <= 12_000 and String.valid?(text))) ->
        {:ok,
         {:start_step, id,
          %{folder: folder, ticket: ticket, branch: branch, step: step, text: text}}}

      true ->
        wrong(id)
    end
  end

  def from_server("follow_step", %{"id" => id} = fields) when map_size(fields) == 1,
    do: if(id?(id), do: {:ok, {:follow_step, id}}, else: wrong(nil))

  def from_server("stop_step", %{"id" => id} = fields) when map_size(fields) == 1,
    do: if(id?(id), do: {:ok, {:stop_step, id}}, else: wrong(nil))

  def from_server("step_text", %{"id" => id, "text" => text} = fields)
      when map_size(fields) == 2 do
    cond do
      not id?(id) ->
        wrong(nil)

      is_binary(text) and text != "" and byte_size(text) <= 4_000 and String.valid?(text) ->
        {:ok, {:step_text, id, text}}

      true ->
        wrong(id)
    end
  end

  def from_server("result_saved", %{"result" => result} = fields) when map_size(fields) == 1,
    do: if(id?(result), do: {:ok, {:result_saved, result}}, else: wrong(nil))

  def from_server(name, fields)
      when name in ~w(read read_folder replaced start_step follow_step stop_step step_text result_saved),
      do: wrong(good_id(fields))

  def from_server(_name, fields), do: {:error, good_id(fields), "unknown_message"}

  @doc "Checks a message on the server."
  def from_computer("add", %{"key_hash" => hash} = fields) when map_size(fields) == 1 do
    if is_binary(hash) and hash =~ ~r/\A[0-9a-f]{64}\z/, do: {:ok, {:add, hash}}, else: wrong()
  end

  def from_computer("state", %{"id" => id, "clones" => clones} = fields)
      when map_size(fields) == 4 do
    version = fields["version"]
    rex = fields["rex"]

    if (id == nil or id?(id)) and is_binary(version) and version =~ ~r/\A[\w.+-]{1,40}\z/ and
         rex in ~w(works off not_installed) and items?(clones, &clone?/1),
       do: {:ok, {:state, id, %{version: version, rex: rex, clones: clones}}},
       else: wrong()
  end

  def from_computer("folder", %{"id" => id, "clone" => clone} = fields)
      when map_size(fields) == 2,
      do: if(id?(id) and clone?(clone), do: {:ok, {:folder, id, clone}}, else: wrong())

  def from_computer("refused", %{"id" => id, "reason" => reason} = fields)
      when map_size(fields) == 2 do
    if (id == nil or id?(id)) and reason in @reasons,
      do: {:ok, {:refused, id, reason}},
      else: wrong()
  end

  # Part 2: what a step does now, and its result. The server uses each identifier of a result one time.
  def from_computer("step", %{"id" => id, "state" => state, "lines" => lines} = fields)
      when map_size(fields) == 3 do
    if id?(id) and state in @step_states and lines?(lines, 4_000),
      do: {:ok, {:step, id, %{state: state, lines: lines}}},
      else: wrong()
  end

  def from_computer("result", %{"id" => id, "result" => result, "state" => state} = fields)
      when map_size(fields) == 7 do
    %{"status" => status, "summary" => summary, "commit" => commit, "action" => action} =
      Map.merge(%{"status" => :none, "summary" => 0, "commit" => 0, "action" => 0}, fields)

    if id?(id) and id?(result) and state in @result_states and
         (status == nil or (is_integer(status) and status in 0..255)) and lines?(summary, 2_000) and
         (commit == nil or (is_binary(commit) and commit =~ ~r/\A[0-9a-f]{40,64}\z/)) and
         (action == nil or action in @actions),
       do:
         {:ok,
          {:result, id,
           %{
             result: result,
             state: state,
             status: status,
             summary: summary,
             commit: commit,
             action: action
           }}},
       else: wrong()
  end

  def from_computer(name, _fields) when name in ~w(add state folder refused step result),
    do: wrong()

  def from_computer(_name, _fields), do: {:error, "unknown_message"}

  @doc "The actions that the file of a computer can forbid."
  def actions, do: @actions

  @doc "The name of a step: the fixed name, also with the part before it, such as `apps/web:screens`."
  def step?(step),
    do: is_binary(step) and step =~ ~r"\A[a-z0-9][a-z0-9/_.-]{0,80}(:[a-z0-9][a-z0-9-]{0,29})?\z"

  @doc "The number of a ticket, such as `7` or `APP-7`."
  def ticket?(ticket), do: is_binary(ticket) and ticket =~ ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,39}\z/

  @doc "The name of a branch that Git accepts, and that is no option of a command."
  def branch?(branch) do
    is_binary(branch) and branch =~ ~r"\A[A-Za-z0-9][A-Za-z0-9/_.-]{0,199}\z" and
      not String.contains?(branch, ["..", "//", "@{"]) and
      not String.ends_with?(branch, [".lock", "/", "."])
  end

  # Some lines of plain text. A tab and a new line are possible, and no other control character.
  defp lines?(text, longest) do
    is_binary(text) and String.valid?(text) and byte_size(text) <= longest and
      not (text =~ ~r/[\x00-\x08\x0b-\x1f\x7f]/)
  end

  @doc "If a computer can send this name of a clone or a worktree."
  def folder?(folder) do
    text?(folder, 1_000) and
      not Enum.any?(String.split(folder, "/"), &(&1 in ["", ".", ".."]))
  end

  @doc """
  The same clones, for the computer before it sends them, so that one value cannot make the server
  refuse the others. A value that the server refuses is nil, which says "not known". An item with a
  name that no message can have, and a second item with the same name, are not in the list.
  `worktrees_outside` is nil when a worktree is missing for its name or for the longest list.
  """
  def acceptable(clones), do: clones |> Enum.map(&acceptable_clone/1) |> named()

  defp acceptable_clone(%{"worktrees" => all} = clone) do
    worktrees = all |> Enum.map(&known(&1, @worktree)) |> named()
    complete? = length(worktrees) <= @most and Enum.all?(all, &folder?(&1["folder"]))
    outside = if complete?, do: clone["worktrees_outside"]

    %{clone | "worktrees" => Enum.take(worktrees, @most), "worktrees_outside" => outside}
    |> known(@clone)
  end

  defp known(item, names),
    do: Map.new(names, &{&1, if(good?(&1, item[&1]), do: item[&1])})

  defp named(items),
    do: items |> Enum.filter(&folder?(&1["folder"])) |> Enum.uniq_by(& &1["folder"])

  defp clone?(clone), do: item?(clone, @clone)
  defp worktree?(worktree), do: item?(worktree, @worktree)

  defp item?(%{} = item, names),
    do: map_size(item) == length(names) and Enum.all?(names, &field?(item, &1))

  defp item?(_other, _names), do: false

  defp field?(item, name), do: is_map_key(item, name) and good?(name, item[name])

  # The rule of each field of a clone and of a worktree, for both sides.
  defp good?("folder", folder), do: folder?(folder)
  defp good?("repository", name), do: repository?(name)
  defp good?("branch", branch), do: branch == nil or text?(branch, 500)
  # Nil says that Git gave no answer, and this text says that there is no commit.
  defp good?("last_commit_at", time), do: time in [nil, "none"] or time(time) != nil
  defp good?("worktrees", worktrees), do: items?(worktrees, &worktree?/1)
  defp good?(name, number) when name in ~w(changes worktrees_outside), do: number?(number)

  # No folder can be in the list two times.
  defp items?(items, check) do
    is_list(items) and length(items) <= @most and Enum.all?(items, check) and
      items |> Enum.uniq_by(& &1["folder"]) |> length() == length(items)
  end

  defp repository?(nil), do: true

  defp repository?(name),
    do: is_binary(name) and name =~ ~r"\A[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}\z"

  # Nil says that Git gave no answer.
  defp number?(number),
    do: number == nil or (is_integer(number) and number in 0..10_000_000)

  @doc "The time in UTC, or nil when a page cannot show it. Erlang knows no local time long before 1970."
  def time(text) do
    with true <- text?(text, 40),
         {:ok, %{year: year} = time, _offset} when year in 1970..9999 <-
           DateTime.from_iso8601(text),
         do: time,
         else: (_ -> nil)
  end

  @doc "If this is one line of text that is not longer than this."
  def text?(text, longest) do
    is_binary(text) and String.printable?(text) and String.length(text) <= longest and
      not (text =~ ~r/[\x00-\x1f\x7f]/)
  end

  defp good_id(%{"id" => id}), do: if(id?(id), do: id)
  defp good_id(_fields), do: nil

  defp id?(id), do: is_binary(id) and id =~ ~r/\A[A-Za-z0-9_-]{1,64}\z/

  defp wrong, do: {:error, "wrong_message"}
  defp wrong(id), do: {:error, id, "wrong_message"}
end
