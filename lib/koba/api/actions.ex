defmodule Koba.Api.Actions do
  @moduledoc """
  What a program can do in Koba. It is an Ash resource, so Ash has the fields, their types, and their limits,
  and MCP, the API, and `koba act` read them from here. A new action is one new line in `@actions`. See
  `docs/specs/k84-act-through-mcp.md`.

  A function gets the fields that the program gave, with texts as keys. It gives `{:ok, map}` or
  `{:error, code, text}`.
  """
  use Ash.Resource, domain: Koba.Api

  alias Koba.Api.Actions.{Jobs, Places, Plans, Queue, Settings, Tickets}
  alias Koba.ServerMode
  alias Koba.Work.{Capacity, Models}

  @kinds Enum.map(Koba.Work.kinds(), &String.to_atom/1)
  @models Enum.map(["default" | Models.names()], &String.to_atom/1)
  @model_keys Enum.map(Enum.map(Models.places(), & &1.key) ++ ["better"], &String.to_atom/1)

  # Each field with its type, its limits, and its text.
  @fields [
    kind: {:atom, [one_of: @kinds], "The kind of the branch"},
    place: {:atom, [one_of: [:headless, :rex]], "Where agents work"},
    due: {:atom, [one_of: [:today, :week, :later]], "When it is due"},
    to: {:atom, [one_of: [:up, :down, :next]], "Where it goes"},
    status: {:atom, [one_of: [:backlog, :todo]], "The status of the new ticket"},
    part: {:atom, [one_of: [:checks, :report, :"dry-run", :publish]], "The step of the review"},
    model: {:atom, [one_of: @models], "The model. default is the one of Claude Code"},
    for: {:atom, [one_of: @model_keys], "The step, fix, or better"},
    step: {:integer, [min: 1, max: 20], "A step from 1 to 20"},
    heavy_steps:
      {:integer, [min: 0, max: Capacity.ceiling()], "The heavy steps at the same time"},
    load: {:integer, [min: 0, max: 10_000], "The highest load in percent"},
    dollars: {:float, [min: 0, max: 100_000], "Dollars for one day"},
    on: {:boolean, [], "true or false"},
    skipped: {:boolean, [], "true when agents skip the step"},
    confirm: {:boolean, [], "true, when the person agrees"},
    spec: {:string, [max_length: 7_000, allow_empty?: true], "The spec of the draft"},
    plan_text: {:string, [max_length: 7_000, allow_empty?: true], "The plan of the draft"},
    message: {:string, [max_length: 4_000], "The words of the person for the agent"},
    text: {:string, [max_length: 4_000], "The words of the person"},
    answer: {:string, [max_length: 4_000], "The name of an answer, or other words"},
    parts: {:string, [], "The names of parts, with commas between them"},
    server: {:string, [], "The name of a Rex server"},
    folder: {:string, [], "The path of a folder"},
    title: {:string, [], "The title of the draft"},
    name: {:string, [], "The name of the computer"},
    task: {:string, [], "The ID of a task"},
    computer: {:string, [], "The ID of a computer"},
    target: {:string, [], "Where the ticket goes, such as github"},
    after: {:string, [], "A ticket of the same repository that must be done first"},
    repository: {:string, [], "The repository as owner/name"},
    number: {:string, [], "The number of the ticket: 7 on GitHub, or APP-7 on Linear"},
    question: {:integer, [min: 1, max: 9_000_000_000], "The ID of the question"},
    plan: {:integer, [min: 1, max: 9_000_000_000], "The ID of the plan"},
    item: {:integer, [min: 1, max: 9_000_000_000], "The ID of the item"},
    project: {:integer, [min: 1, max: 9_000_000_000], "The ID of the project"},
    warning: {:integer, [min: 1, max: 9_000_000_000], "The ID of the warning"},
    notification: {:integer, [min: 1, max: 9_000_000_000], "The ID of the notification"}
  ]

  @ticket ~w(repository number)a
  @options ~w(kind place server step message)a

  # The name, the function, the fields that it needs, the other fields, and what it does.
  @actions [
    {:start, &Tickets.start/1, @ticket, @options,
     "Starts an agent on a ticket, or gives the run that is active. It costs money"},
    {:stop, &Tickets.stop/1, @ticket, [], "Stops the active run of a ticket. Its worktree stays"},
    {:say, &Tickets.say/1, @ticket, ~w(step message)a,
     "Sends a message to the newest run of a ticket, or sends it to a step, or both"},
    {:answer, &Tickets.answer/1, ~w(question answer)a, [],
     "Answers a question that a program can answer"},
    {:show_in_rex, &Tickets.show_in_rex/1, @ticket, ~w(step)a,
     "Shows the newest run of a ticket in the Rex app, or the tab of one step"},
    {:stop_push, &Tickets.stop_push/1, @ticket, [],
     "Takes the permission to push away from the active run. Only the page can give it"},
    {:read_tickets, &Jobs.read_tickets/1, [], [], "Reads the tickets of all repositories now"},
    {:queue_add, &Queue.add/1, @ticket, @options ++ ~w(due after)a,
     "Adds a ticket at the end of the queue. When the queue works, Koba starts it at its turn"},
    {:queue_start, &Queue.start/1, [], [],
     "Starts the queue. It then starts agents, and they cost money"},
    {:queue_pause, &Queue.pause/1, [], [],
     "Pauses the queue. The open steps end, and no other one starts"},
    {:queue_move, &Queue.move/1, @ticket ++ ~w(to)a, [],
     "Moves a ticket that waits: up, down, or next, which is the first place of today"},
    {:queue_due, &Queue.due/1, @ticket ++ ~w(due)a, [],
     "Changes when a ticket of the queue is due"},
    {:queue_again, &Queue.again/1, @ticket, [],
     "Tries a ticket of the queue again that could not start"},
    {:queue_remove, &Queue.remove/1, @ticket, [], "Takes a ticket that waits out of the queue"},
    {:queue_cost, &Queue.cost/1, ~w(dollars)a, [],
     "Sets the highest cost of a day. 0 is no limit"},
    {:agents_place, &Settings.place/1, ~w(place)a, ~w(server)a,
     "Sets where new agents work. Without server, Rex works on this computer"},
    {:agents_folder, &Settings.folder/1, ~w(server)a, ~w(folder)a,
     "Sets the folder of the repositories on a Rex server. Without folder, it goes away"},
    {:agents_limits, &Settings.limits/1, [], ~w(heavy_steps load)a,
     "Sets how many heavy steps work at the same time, and the highest load. 0 is automatic"},
    {:rex_start, &Settings.rex/1, [], [], "Starts the Rex server of this computer"},
    {:model, &Settings.model/1, ~w(for model)a, [],
     "Sets the model of a step, of fix (a correction of a program), or of better (after a failure)"},
    {:short_reviews, &Settings.short_reviews/1, ~w(on)a, [],
     "Says if a later review reads only what changed"},
    {:step_save, &Settings.step_save/1, ~w(step)a, ~w(repository text skipped)a,
     "Saves the instructions of a step, for all repositories or for one, and if agents skip it"},
    {:step_reset, &Settings.step_reset/1, ~w(step)a, ~w(repository)a,
     "Removes your instructions of a step, so the more general ones apply"},
    {:plan_start, &Plans.start/1, ~w(repository text)a, [],
     "Makes drafts of tickets from an idea. A model works on it, and it costs money"},
    {:plan_revise, &Plans.revise/1, ~w(plan text)a, [],
     "Asks the model to change the drafts of a plan"},
    {:plan_again, &Plans.again/1, ~w(plan)a, [],
     "Writes the drafts of a plan again, for the selected parts"},
    {:plan_edit, &Plans.edit/1, ~w(item)a, ~w(title spec plan_text parts)a,
     "Changes a draft. A field that is not there stays"},
    {:plan_add, &Plans.add/1, ~w(item status)a, ~w(target)a,
     "Makes a ticket in GitHub or Linear from a draft"},
    {:plan_todo, &Plans.todo/1, ~w(item)a, [], "Moves a ticket of a plan from Backlog to Todo"},
    {:plan_drop, &Plans.drop/1, ~w(item)a, [], "Removes a draft"},
    {:plan_close, &Plans.close/1, ~w(plan)a, [],
     "Removes a plan with its drafts. Its tickets stay"},
    {:task_run, &Jobs.run/1, ~w(task)a, [], "Runs a review or a regular read now"},
    {:task_stop, &Jobs.stop/1, ~w(task)a, [], "Stops the run of a review that works"},
    {:task_pause, &Jobs.pause/1, ~w(task on)a, [],
     "Pauses the schedule of a review, or lets it go on"},
    {:task_step, &Jobs.step/1, ~w(task part)a, ~w(project confirm)a,
     "Runs one step of the newest run of a review, for one project or for all that are left. publish sends to Discord"},
    {:task_unqueue, &Jobs.unqueue/1, ~w(task)a, [], "Takes a task out of its queue"},
    {:warning_dismiss, &Jobs.dismiss/1, ~w(warning)a, [], "Removes a warning of the tasks"},
    {:notification_done, &Places.done/1, ~w(notification)a, [],
     "Marks a notification as done. This answers no question"},
    {:notifications_done, &Places.all_done/1, [], [], "Marks all notifications as done"},
    {:discord, &Places.discord/1, ~w(repository on)a, ~w(confirm)a,
     "Turns the messages of a repository to Discord on or off"},
    {:discord_again, &Places.again/1, ~w(notification)a, ~w(confirm)a,
     "Sends the failed message of a notification to Discord again"},
    {:computer_add, &Places.add/1, ~w(name)a, [],
     "Makes the code that adds a computer. The code works one time, for a short time"},
    {:computer_read, &Places.read/1, ~w(computer)a, ~w(folder)a,
     "Asks a computer to read its clones now, or one folder"},
    {:computer_remove, &Places.remove/1, ~w(computer)a, ~w(confirm)a,
     "Removes a computer and its saved state"}
  ]

  # The pages of a server also permit these.
  @server ~w(read_tickets notification_done notifications_done computer_add computer_read computer_remove)a

  @only_page %{
    "work/work-accept" => "An agent with the key could accept the questions about its own work.",
    "work/work-key" => "A key can answer a question of Claude Code about a permission.",
    "work/work-trust" => "Only a person can trust the files of a repository.",
    "work/work-push" => "Only a person can permit a push. The action stop_push takes it away.",
    "models/save-profile" => "A profile gives an agent an account and a budget.",
    "models/save-policy" => "A policy gives an agent an account and a budget.",
    "models/setup-local" => "A profile gives an agent an account and a budget.",
    "models/disable-policy" => "It removes the limits of an agent."
  }

  resource do
    require_primary_key? false
  end

  actions do
    for {name, function, needed, optional, about} <- @actions do
      action name, :map do
        description about

        for field <- needed ++ optional do
          {type, limits, text} = @fields[field]

          argument field, type,
            allow_nil?: field not in needed,
            constraints: limits,
            description: text
        end

        run {Koba.Api.Actions.Call, function: function}
      end
    end
  end

  @doc "What a program cannot do, by the event of the page, with the reason."
  def only_page, do: @only_page

  def names, do: for(action <- Ash.Resource.Info.actions(__MODULE__), do: to_string(action.name))

  @doc "Each action with its fields, as Ash has them."
  def list do
    actions =
      for action <- Ash.Resource.Info.actions(__MODULE__) do
        %{
          name: action.name,
          about: action.description,
          fields: Enum.map(action.arguments, &field/1)
        }
      end

    %{actions: actions, only_on_the_page: @only_page}
  end

  defp field(argument) do
    %{
      name: argument.name,
      about: argument.description,
      needed: not argument.allow_nil?,
      values: argument.constraints[:one_of]
    }
  end

  @doc "Does an action. Without a name, it gives the list."
  def run(name, fields \\ %{})
  def run(nil, fields) when fields in [nil, %{}], do: {:ok, list()}

  def run(name, fields) do
    action = Enum.find(Ash.Resource.Info.actions(__MODULE__), &(to_string(&1.name) == name))

    cond do
      action == nil ->
        wrong("Koba does not know this action. The names are #{Enum.join(names(), ", ")}.")

      not is_map(fields) ->
        wrong("The fields must be a JSON object.")

      # The database cannot keep a zero character.
      Enum.any?(fields, fn {_name, value} -> is_binary(value) and value =~ "\0" end) ->
        wrong("A field has a character that Koba cannot keep.")

      ServerMode.on?() and action.name not in @server ->
        {:error, "no_work_here", ServerMode.text()}

      true ->
        input = Ash.ActionInput.for_action(__MODULE__, action.name, text_number(fields))
        if input.valid?, do: call(input), else: wrong(input.errors, action)
    end
  end

  defp call(input) do
    case Ash.run_action!(input) do
      %{error: {code, text}} -> {:error, code, text}
      answer -> {:ok, Map.put(answer, :action, input.action.name)}
    end
  end

  # The answers have a number of GitHub as a number.
  defp text_number(%{"number" => number} = fields) when is_integer(number),
    do: %{fields | "number" => to_string(number)}

  defp text_number(fields), do: fields

  # The errors of Ash can have a value of the request, so only the names of the fields go into the text.
  defp wrong(errors, action) do
    fields = Enum.map(action.arguments, & &1.name)
    bad = for error <- errors, name = Map.get(error, :field), name in fields, uniq: true, do: name

    if bad == [] do
      wrong("The fields of #{action.name} are: #{Enum.join(fields, ", ")}.")
    else
      about = for field <- action.arguments, field.name in bad, do: help(field)
      wrong("Koba cannot use #{Enum.join(bad, " and ")}. #{Enum.join(about, " ")}")
    end
  end

  defp help(%{constraints: limits} = field) do
    values = if list = limits[:one_of], do: " It is one of #{Enum.join(list, ", ")}."
    "#{field.name}: #{field.description}.#{values}"
  end

  defp wrong(text), do: {:error, "wrong_arguments", text}
end
