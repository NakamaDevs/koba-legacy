defmodule Koba.Mado.Screens do
  @moduledoc """
  The three surfaces of the interface Mado, as A2UI components: `tell`, `timeline`, and `more`. Each
  function gets the state of one connection and gives the root node. `docs/mado.md` has the contract, and
  `docs/specs/k102-mado-a2ui.md` the decisions.
  """

  alias Koba.Api.{Actions, Pages}
  alias Koba.Mado.{Conversations, Data, Request, Ui}

  @tickets ~w(start stop say pause continue continue_held pause_all continue_all set_aside bring_back answer
              show_in_rex rex_check stop_push read_tickets)
  @groups [
    {"Queue", ~w(queue)},
    {"Releases", ~w(release releases target demo fault)},
    {"Plans", ~w(plan)},
    {"Tasks and findings", ~w(task review warning triage fix finding slow)},
    {"Notifications", ~w(notification notifications discord)},
    {"Settings of the agents", ~w(agents rex model short profile step)},
    {"Computers", ~w(computer)},
    {"Environments and clean-up", ~w(environment cleanup)},
    {"Drafts and memory", ~w(draft memory)},
    {"Outbox", ~w(fields outbox)},
    {"Koba", ~w(update)}
  ]

  ## tell

  def tell(state) do
    Ui.column("root", [
      Ui.text("tell_title", "What do you want done?", "heading"),
      Ui.field(
        "tell_field",
        "Tell Koba what to do",
        "/request/text",
        "For koba, add a dark mode",
        "longText"
      ),
      Ui.row("tell_buttons", [
        Ui.button(
          "tell_go",
          "Tell Koba",
          "request",
          %{},
          %{"text" => "/request/text"},
          "primary"
        ),
        Ui.button("tell_more", "More", "more", %{}, %{}, "borderless")
      ]),
      state.busy && Ui.text("tell_busy", state.busy, "notice"),
      state.notice && Ui.text("tell_notice", state.notice, "notice", 1_000),
      Ui.text("talks_title", "Conversations (#{length(state.conversations)})", "heading"),
      state.conversations == [] && Ui.text("talks_none", "No conversation yet.", "muted"),
      for(conversation <- state.conversations, do: conversation(conversation, state))
    ])
  end

  defp conversation(conversation, state) do
    id = "c#{conversation.id}"

    if expanded?(conversation, state),
      do: Ui.card(id, Ui.column("#{id}_in", open(id, conversation, state))),
      else:
        Ui.row("#{id}_closed", [
          Ui.text("#{id}_line", "#{where(conversation)} #{conversation.title}", "muted", 120),
          Ui.button(
            "#{id}_open",
            "Open",
            "open_talk",
            %{"conversation" => conversation.id},
            %{},
            "borderless"
          )
        ])
  end

  @doc "If the region shows all of a conversation. An open one shows, until the owner hides it."
  def expanded?(conversation, state) do
    MapSet.member?(state.expanded, conversation.id) or
      (conversation.state == "open" and not MapSet.member?(state.hidden, conversation.id))
  end

  defp open(id, conversation, state) do
    story = state.stories[conversation.id]
    pending = Conversations.pending(conversation)
    questions = Enum.filter(state.questions, &ticket?(&1, conversation))
    path = "/talk/#{id}"

    [
      Ui.row("#{id}_head", [
        Ui.text("#{id}_where", where(conversation), "muted"),
        Ui.text(
          "#{id}_state",
          if(conversation.state == "open", do: "Open", else: "Ended"),
          "muted"
        )
      ]),
      Ui.text("#{id}_title", conversation.title, "title", 200),
      for({line, index} <- Enum.with_index(story.lines), do: line("#{id}_l#{index}", line)),
      story.step &&
        Ui.steps("#{id}_steps", elem(story.step, 0), 20, elem(story.step, 1), story.phase),
      for(question <- questions, do: question("#{id}_q#{question.id}", question)),
      pending && pending(id, conversation, pending),
      Ui.field("#{id}_field", "Write more in this conversation", path),
      Ui.row("#{id}_buttons", [
        Ui.button("#{id}_send", "Send", "request", %{"conversation" => conversation.id}, %{
          "text" => path
        }),
        if(conversation.state == "open",
          do:
            Ui.button(
              "#{id}_close",
              "Close",
              "close_talk",
              %{"conversation" => conversation.id},
              %{},
              "borderless"
            ),
          else:
            Ui.button(
              "#{id}_hide",
              "Hide",
              "hide_talk",
              %{"conversation" => conversation.id},
              %{},
              "borderless"
            )
        )
      ])
    ]
  end

  defp line(id, line) do
    Ui.row(
      id,
      [
        Ui.text("#{id}_at", clock(line.at), "muted"),
        Ui.text("#{id}_who", line.who, "muted"),
        Ui.text("#{id}_text", line.text, "body", 1_500)
      ],
      %{"align" => "start"}
    )
  end

  defp pending(id, conversation, %{kind: "proposal", data: proposal}) do
    context = %{"conversation" => conversation.id}

    Ui.card(
      "#{id}_plan",
      Ui.column("#{id}_plan_in", [
        Ui.text("#{id}_plan_title", "I will do this", "heading"),
        proposal(id, proposal),
        Ui.row("#{id}_plan_buttons", [
          Ui.button("#{id}_do", "Do it", "do", context, %{}, "primary"),
          Ui.button("#{id}_change", "Change", "change", context, %{}, "borderless")
        ])
      ])
    )
  end

  defp pending(id, conversation, %{kind: "candidates", data: %{"proposals" => proposals}}) do
    Ui.column("#{id}_which", [
      for {proposal, index} <- Enum.with_index(proposals) do
        Ui.button(
          "#{id}_which_#{index}",
          label(proposal),
          "choose",
          %{"conversation" => conversation.id, "index" => index}
        )
      end
    ])
  end

  defp proposal(id, %{"action" => name, "fields" => fields}) do
    [
      Ui.fact("#{id}_plan_action", "Action", name),
      Ui.text("#{id}_plan_about", Request.about(name), "muted", 600),
      for(
        {field, value} <- Enum.sort(fields),
        do: Ui.fact("#{id}_plan_f_#{field}", field, value, 1_500)
      )
    ]
  end

  @doc "A proposal in one line, for a button and for the history."
  def label(%{"action" => name, "fields" => fields}) do
    case fields do
      %{"repository" => repository, "number" => number} -> "#{name} #{repository} #{mark(number)}"
      %{"repository" => repository} -> "#{name} #{repository}"
      %{"question" => question, "answer" => answer} -> "answer question #{question}: #{answer}"
      _ -> name
    end
  end

  ## A question of an agent

  @doc "A question with its real answers as buttons, or the place where the owner answers it."
  def question(id, question) do
    best = question.recommended && question.recommended.answer

    Ui.column(id, [
      Ui.text("#{id}_text", question.question, "body", 1_500),
      question.why_now && Ui.text("#{id}_why", question.why_now, "muted", 600),
      if question.id == nil or question.only_page do
        Ui.text(
          "#{id}_page",
          "Koba does not answer this question here. Answer it on the page of the ticket: #{page(question)}",
          "notice"
        )
      else
        [
          best &&
            Ui.text(
              "#{id}_best",
              "Koba recommends \"#{Ui.plain(best, 60)}\". #{question.recommended.reason}",
              "muted",
              600
            ),
          Ui.row(
            "#{id}_answers",
            for {answer, index} <- Enum.with_index(question.answers) do
              Ui.button(
                "#{id}_a#{index}",
                answer.name,
                "answer",
                %{"question" => question.id, "answer" => answer.name},
                %{},
                if(answer.name == best, do: "primary")
              )
            end
          )
        ]
      end
    ])
  end

  defp page(question), do: "/tickets/#{question.repository}/#{question.number}"

  ## timeline

  def timeline(state) do
    shown = Enum.take(state.entries, state.limit)
    rest = length(state.entries) - length(shown)

    Ui.column("root", [
      Ui.text("timeline_title", "Timeline", "heading"),
      shown == [] && Ui.text("timeline_none", "Nothing occurred yet.", "muted"),
      for(entry <- shown, do: entry(entry, state)),
      rest > 0 &&
        Ui.row("timeline_more_row", [
          Ui.text("timeline_rest", "#{rest} more.", "muted"),
          Ui.button("timeline_more", "Show more", "more_timeline")
        ])
    ])
  end

  defp entry(entry, state) do
    id = "t_#{entry.key}"

    talk =
      entry[:talk] || (entry.repository && entry.number && state.by_ticket[ticket_key(entry)])

    Ui.card(
      id,
      Ui.column("#{id}_in", [
        Ui.row("#{id}_head", [
          Ui.text("#{id}_at", Ui.time(entry.at), "muted"),
          Ui.text("#{id}_where", where(entry), "muted"),
          Ui.text("#{id}_kind", entry.kind, "muted")
        ]),
        if(entry[:question],
          do: question("#{id}_q", entry.question),
          else: Ui.text("#{id}_line", entry.line, "body", 300)
        ),
        talk &&
          Ui.button(
            "#{id}_talk",
            "Open the conversation",
            "open_talk",
            %{"conversation" => talk},
            %{},
            "borderless"
          )
      ])
    )
  end

  defp ticket_key(entry), do: {String.downcase(entry.repository), to_string(entry.number)}

  ## more

  def more(%{more: %{open: nil} = more}) do
    find = fold(more.search)
    actions = Enum.filter(Actions.list().actions, &found?(&1, find))
    pages = Enum.filter(Pages.all(), &found?(&1, find))

    groups =
      actions
      |> Enum.group_by(&group(to_string(&1.name)))
      |> Enum.sort_by(fn {name, _} -> name end)

    Ui.column("root", [
      Ui.row("more_head", [
        Ui.text("more_title", "More: all actions and pages of Koba", "heading"),
        Ui.button("more_home", "Back", "home", %{}, %{}, "borderless")
      ]),
      Ui.row("more_find", [
        Ui.field("more_field", "Search an action or a page", "/more/search"),
        Ui.button("more_search", "Search", "search", %{}, %{"text" => "/more/search"})
      ]),
      (actions == [] and pages == []) &&
        Ui.text("more_none", "Koba has no action and no page with these words.", "notice"),
      for {group, list} <- groups do
        [
          Ui.text("more_g_#{group}", "#{group} (#{length(list)})", "heading"),
          for(
            action <- list,
            do: choice("more_a_#{action.name}", action.name, action.about, "open_action")
          )
        ]
      end,
      pages != [] && Ui.text("more_pages", "Pages (#{length(pages)})", "heading"),
      for(page <- pages, do: choice("more_p_#{page.name}", page.name, page.about, "open_page"))
    ])
  end

  def more(%{more: %{open: %{kind: :action, name: name}} = more}) do
    action = Enum.find(Actions.list().actions, &(to_string(&1.name) == name))
    context = %{"name" => name, "conversation" => more.open[:conversation]}

    Ui.column("root", [
      back(),
      Ui.text("form_title", name, "title"),
      Ui.text("form_about", action.about, "muted", 600),
      fields(action.fields),
      Ui.row("form_buttons", [
        Ui.button("form_do", "Do it", "run_action", context, bound(action.fields), "primary")
      ]),
      result(more.result, more.limit)
    ])
  end

  def more(%{more: %{open: %{kind: :page, name: name} = open} = more}) do
    page = Enum.find(Pages.all(), &(&1.name == name))
    form? = (page[:needs] || []) != []

    asked =
      for field <- page.fields,
          do: %{name: field, needed: field in (page[:needs] || []), about: "", values: nil}

    Ui.column("root", [
      back(),
      Ui.text("page_title", "Page #{name} (#{page.address})", "title"),
      Ui.text("page_about", page.about, "muted", 800),
      form? && fields(asked),
      form? &&
        Ui.row("page_buttons", [
          Ui.button("page_read", "Read", "read_page", %{"name" => name}, bound(asked), "primary")
        ]),
      result(open[:answer], more.limit),
      for {part, index} <- Enum.with_index((is_tuple(open[:answer]) && next(open.answer)) || []) do
        Ui.button(
          "page_next_#{index}",
          "Next items of #{part.part} (#{part.offset + part.shown} of #{part.total})",
          "read_page",
          %{"name" => name, "next" => Jason.encode!(part.next)}
        )
      end
    ])
  end

  defp next({:ok, _text, %{more: more}}) when is_list(more), do: more
  defp next(_answer), do: []

  defp back,
    do:
      Ui.row("more_back_row", [
        Ui.button("more_back", "Back to More", "more_back", %{}, %{}, "borderless"),
        Ui.button("more_home", "Home", "home", %{}, %{}, "borderless")
      ])

  defp choice(id, name, about, action) do
    Ui.row(
      id,
      [
        Ui.button("#{id}_open", name, action, %{"name" => to_string(name)}),
        Ui.text("#{id}_about", about, "muted", 300)
      ],
      %{"align" => "start"}
    )
  end

  defp fields(fields) do
    for field <- fields do
      values = if field.values, do: " One of: #{Enum.join(field.values, ", ")}.", else: ""
      needed = if field.needed, do: " (needed)", else: ""
      about = if field.about in [nil, ""], do: "", else: ": #{field.about}."

      Ui.field(
        "form_f_#{field.name}",
        "#{field.name}#{needed}#{about}#{values}",
        "/form/#{field.name}"
      )
    end
  end

  defp bound(fields), do: Map.new(fields, &{"f_#{&1.name}", "/form/#{&1.name}"})

  defp result(nil, _limit), do: nil

  defp result({kind, text, data}, limit) do
    [
      Ui.divider("result_line"),
      Ui.text("result_text", text, if(kind == :ok, do: "title", else: "notice"), 1_500),
      Data.nodes("result", data, limit),
      Data.cut?(data, limit) && Ui.button("result_more", "Show more", "more_items")
    ]
  end

  defp found?(_item, ""), do: true

  defp found?(item, find) do
    text = fold("#{item.name} #{item.about}")
    find |> String.split() |> Enum.all?(&String.contains?(text, &1))
  end

  defp group(name) do
    first = name |> String.split("_") |> hd()

    cond do
      name in @tickets -> "Tickets and runs"
      found = Enum.find(@groups, fn {_group, firsts} -> first in firsts end) -> elem(found, 0)
      true -> "Other"
    end
  end

  ## Words

  defp where(%{repository: nil}), do: "Koba"
  defp where(%{repository: repository, number: nil}), do: repository
  defp where(%{repository: repository, number: number}), do: "#{repository} #{mark(number)}"

  defp mark(number) do
    text = to_string(number)
    if text =~ ~r/\A\d+\z/, do: "#" <> text, else: text
  end

  defp ticket?(question, %{repository: "" <> repository, number: "" <> number}),
    do:
      String.downcase(question.repository) == String.downcase(repository) and
        to_string(question.number) == number

  defp ticket?(_question, _conversation), do: false

  defp clock(%DateTime{} = at), do: Calendar.strftime(at, "%m-%d %H:%M")

  defp fold(text), do: text |> to_string() |> String.downcase() |> String.trim()
end
