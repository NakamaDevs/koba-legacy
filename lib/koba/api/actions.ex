defmodule Koba.Api.Actions do
  @moduledoc """
  What a program can do in Koba. It is an Ash resource, so Ash has the fields, their types, and their limits,
  and MCP, the API, and `koba act` read them from here. A new action is one new line in `@actions`. See
  `docs/specs/k84-act-through-mcp.md`.

  A function gets the fields that the program gave, with texts as keys. It gives `{:ok, map}` or
  `{:error, code, text}`.
  """
  use Ash.Resource, domain: Koba.Api

  alias Koba.Api.Actions.{Jobs, Places, Plans, Queue, Releases, Settings, Tickets}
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
    dollars: {:float, [min: 0, max: 100_000], "Dollars at API prices for one day"},
    on: {:boolean, [], "true or false"},
    skipped: {:boolean, [], "true when agents skip the step"},
    confirm: {:boolean, [], "true, when the person agrees"},
    build: {:boolean, [], "true to remove only the build output"},
    items: {:string, [], "The names of the items, with commas between them"},
    spec: {:string, [max_length: 7_000, allow_empty?: true], "The spec of the draft"},
    plan_text: {:string, [max_length: 7_000, allow_empty?: true], "The plan of the draft"},
    message: {:string, [max_length: 4_000], "The words of the person for the agent"},
    interrupt: {:boolean, [], "true to interrupt the command that the agent does now"},
    why: {:string, [max_length: 300], "Why the ticket is set aside"},
    text: {:string, [max_length: 4_000], "The words of the person"},
    answer: {:string, [max_length: 4_000], "The name of an answer, or other words"},
    parts: {:string, [], "The names of parts, with commas between them"},
    server: {:string, [], "The name of a Rex server"},
    folder: {:string, [], "The path of a folder"},
    title: {:string, [], "The title of the draft"},
    name: {:string, [], "The name of the computer"},
    task: {:string, [], "The ID of a task"},
    computer: {:string, [], "The ID of a computer"},
    environment:
      {:integer, [min: 1, max: 900], "The number of an environment, from the page computers"},
    leftover:
      {:string, [max_length: 90],
       "The name of a temporary folder or of a machine without an environment, from the page computers"},
    image: {:string, [max_length: 130], "The name of a prepared image, from the page computers"},
    checks: {:atom, [one_of: [:host, :machine]], "Where the check programs of a ticket run"},
    memory_reserve:
      {:integer, [min: 0, max: 1_000_000],
       "The free memory in MiB that stays after a new machine"},
    disk_reserve:
      {:integer, [min: 0, max: 10_000_000], "The free disk in MiB that stays after a new machine"},
    idle:
      {:integer, [min: 0, max: 100_000],
       "The minutes without work after which a machine sleeps. 0 is never"},
    computer_step: {:string, [], "The ID of a step on a computer"},
    step_name: {:string, [], "The fixed name of a step, such as checks"},
    branch: {:string, [], "The name of the branch of the ticket"},
    target: {:string, [], "Where the ticket goes, such as github"},
    after: {:string, [], "A ticket of the same repository that must be done first"},
    repository: {:string, [], "The repository as owner/name"},
    version: {:string, [], "The version of a release, such as 1.2.0"},
    size: {:string, [], "The size of a demo video: 1:1, 16:9, or 9:16"},
    cause: {:string, [], "The ticket that caused the fault. Without it: not known"},
    number: {:string, [], "The number of the ticket: 7 on GitHub, or APP-7 on Linear"},
    question: {:integer, [min: 1, max: 9_000_000_000], "The ID of the question"},
    plan: {:integer, [min: 1, max: 9_000_000_000], "The ID of the plan"},
    item: {:integer, [min: 1, max: 9_000_000_000], "The ID of the item"},
    project: {:integer, [min: 1, max: 9_000_000_000], "The ID of the project"},
    warning: {:integer, [min: 1, max: 9_000_000_000], "The ID of the warning"},
    event: {:integer, [min: 1, max: 9_000_000_000], "The ID of the event, from the page triage"},
    finding:
      {:integer, [min: 1, max: 9_000_000_000_000], "The ID of the finding, from the page errors"},
    notification: {:integer, [min: 1, max: 9_000_000_000], "The ID of the notification"},
    slow_finding: {:string, [], "The key of a finding of slow delivery, from the page slow"},
    fact: {:integer, [min: 1, max: 9_000_000_000], "The ID of a fact of the page memory"},
    use:
      {:atom, [one_of: [:claude, :fix, :review]],
       "The kind of step: work, a correction, or a review"},
    first:
      {:string, [allow_empty?: true],
       "The ID of the first profile. Empty is the order of the policy"},
    second:
      {:string, [allow_empty?: true],
       "The ID of the second profile, or wait. Empty is the order of the policy"}
  ]

  @ticket ~w(repository number)a
  @options ~w(kind place server step message)a

  # The name, the function, the fields that it needs, the other fields, and what it does.
  @actions [
    {:start, &Tickets.start/1, @ticket, @options,
     "Starts an agent on a ticket, or gives the run that is active. It costs money"},
    {:stop, &Tickets.stop/1, @ticket, [], "Stops the active run of a ticket. Its worktree stays"},
    {:say, &Tickets.say/1, @ticket, ~w(step message interrupt)a,
     "Sends a message to the newest run of a ticket, or sends it to a step, or both. An agent that works gets a message without a step in its session. interrupt also ends its present command"},
    {:pause, &Koba.Api.Actions.Pause.pause/1, @ticket, [],
     "Pauses the run of a ticket. Its programs end, and its files and its conversation stay"},
    {:continue, &Koba.Api.Actions.Pause.continue/1, @ticket, ~w(message)a,
     "Continues the paused run of a ticket in its step and its conversation. It costs money"},
    {:continue_held, &Koba.Api.Actions.Pause.continue_held/1, @ticket, [],
     "Continues the run of a ticket that waits for a correction of the review of the runs, before the correction is done. It costs money"},
    {:pause_all, &Koba.Api.Actions.Pause.pause_all/1, [], [],
     "Pauses the queue and all agents that work on tickets"},
    {:continue_all, &Koba.Api.Actions.Pause.continue_all/1, [], [],
     "Continues what pause_all paused. The queue starts only when it worked before"},
    {:set_aside, &Koba.Api.Actions.Pause.set_aside/1, @ticket ++ ~w(why)a, [],
     "Takes a ticket out of the way, so the next one starts. Its worktree stays"},
    {:bring_back, &Koba.Api.Actions.Pause.bring_back/1, @ticket, [],
     "Puts a ticket that is set aside back at its step, at the first place of today"},
    {:update, &Koba.Api.Actions.Update.update/1, [], ~w(version confirm)a,
     "Updates the local Koba to a release, such as v0.33.0, or to the newest one. Work that a restart ends needs confirm"},
    {:answer, &Tickets.answer/1, ~w(question answer)a, [],
     "Answers a question that a program can answer"},
    {:show_in_rex, &Tickets.show_in_rex/1, @ticket, ~w(step)a,
     "Shows the newest run of a ticket in the Rex app, or the tab of one step"},
    {:rex_check, &Tickets.rex_check/1, @ticket, [],
     "Asks Rex for the session, the tab and the pane of the newest run of a ticket, and gives the last lines of the pane as plain text. It only reads"},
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
     "Sets the highest cost of a day, in dollars at API prices. 0 is no limit"},
    {:release_add, &Releases.add/1, ~w(repository)a, ~w(due confirm)a,
     "Adds a release of a repository to the queue. A program does it, without a ticket and an agent. The release is public"},
    {:release_move, &Releases.move/1, ~w(repository to)a, [],
     "Moves a release that waits: up, down, or next"},
    {:release_due, &Releases.due/1, ~w(repository due)a, [],
     "Changes when a release of the queue is due"},
    {:release_again, &Releases.again/1, ~w(repository)a, ~w(confirm)a,
     "Goes on with the part of a release that failed"},
    {:release_remove, &Releases.remove/1, ~w(repository)a, [],
     "Takes a release that waits or failed out of the queue. What is public stays public"},
    {:release_automatic_off, &Releases.automatic_off/1, ~w(repository)a, [],
     "Stops the automatic releases of a repository. Only the page can turn them on"},
    {:releases_read, &Releases.read/1, [], [],
     "Reads the releases of all repositories now, for the page releases"},
    {:target_again, &Releases.target_again/1, ~w(repository number target)a, [],
     "Looks again at one destination of the release of a ticket, and at no other one"},
    {:demo_make, &Releases.demo_make/1, ~w(repository version)a, ~w(size)a,
     "Makes the demo video of one release, in the size 1:1, 16:9, or 9:16. A small session of Claude writes the scenes, and it costs money"},
    {:fault_add, &Releases.fault/1, ~w(repository text)a, ~w(version cause)a,
     "Saves a fault that came after a release, with the ticket that caused it"},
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
    {:profile_choice, &Koba.Api.Actions.Profiles.choice/1, ~w(use)a, ~w(first second)a,
     "Sets the first and the second agent profile for one kind of step. It makes no profile and changes no budget"},
    {:profile_preview, &Koba.Api.Actions.Profiles.preview/1, ~w(repository number step)a,
     ~w(use server)a,
     "Shows the agent profile that the next attempt of a step gets, and why each other one is excluded. It starts nothing"},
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
    {:review_now, &Jobs.review_now/1, ~w(repository)a, [],
     "Starts a review for only the Linear projects of one repository"},
    {:task_stop, &Jobs.stop/1, ~w(task)a, [], "Stops the run of a review that works"},
    {:task_pause, &Jobs.pause/1, ~w(task on)a, [],
     "Pauses the schedule of a review, or lets it go on"},
    {:task_step, &Jobs.step/1, ~w(task part)a, ~w(project confirm)a,
     "Runs one step of the newest run of a review, for one project or for all that are left. publish sends to Discord"},
    {:task_unqueue, &Jobs.unqueue/1, ~w(task)a, [], "Takes a task out of its queue"},
    {:warning_dismiss, &Jobs.dismiss/1, ~w(warning)a, [], "Removes a warning of the tasks"},
    {:triage_ticket, &Koba.Api.Actions.Triage.ticket/1, ~w(event)a, [],
     "Makes a ticket in the backlog from an event of the triage, or gives the one that exists. It starts no correction"},
    {:triage_ignore, &Koba.Api.Actions.Triage.ignore/1, ~w(event)a, [],
     "Ignores an event of the triage, so that it gets no triage and no ticket"},
    {:fix, &Jobs.fix/1, ~w(finding)a, ~w(repository)a,
     "Makes a ticket from a finding of the tasks, or takes the one that exists, and adds it to the queue"},
    {:finding_draft, &Jobs.draft/1, ~w(finding)a, ~w(repository)a,
     "Makes the draft of a ticket from a finding, or gives the one that exists. It writes to no tracker"},
    {:notification_draft, &Jobs.notice_draft/1, ~w(notification)a, ~w(repository)a,
     "Makes the draft of a ticket from a notification, or gives the one that exists"},
    {:slow_draft, &Jobs.slow_draft/1, ~w(slow_finding)a, [],
     "Makes the draft of a ticket from a finding of slow delivery, or gives the one that exists. It writes to no tracker"},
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
     "Removes a computer and its saved state"},
    {:computer_step_start, &Koba.Api.Actions.ComputerSteps.start/1,
     ~w(computer folder number step_name)a, ~w(branch text)a,
     "Starts a step of a ticket in a clone of another computer. The computer finds the program in its own clone"},
    {:computer_step_text, &Koba.Api.Actions.ComputerSteps.text/1, ~w(computer_step text)a, [],
     "Sends a text to the session of a step on another computer"},
    {:computer_step_stop, &Koba.Api.Actions.ComputerSteps.stop/1, ~w(computer_step)a, [],
     "Stops a step on another computer"},
    {:cleanup_remove, &Koba.Api.Actions.Cleanup.remove/1, ~w(repository)a,
     ~w(number items build confirm)a,
     "Removes worktrees, branches, or only the build output of a ticket from this computer. Without confirm, it names what can go"},
    {:environment_create, &Koba.Api.Actions.Environments.create/1, ~w(repository number)a, [],
     "Makes a virtual machine for a ticket on this computer and starts it. It starts no agent"},
    {:environment_sleep, &Koba.Api.Actions.Environments.sleep/1, ~w(environment)a, [],
     "Lets the machine of an environment sleep. Its disk stays, and its memory is free"},
    {:environment_wake, &Koba.Api.Actions.Environments.wake/1, ~w(environment)a, [],
     "Wakes the machine of an environment that sleeps"},
    {:environment_remove, &Koba.Api.Actions.Environments.remove/1, ~w(environment)a, ~w(confirm)a,
     "Removes the machine of an environment with its disk"},
    {:environment_leftover_remove, &Koba.Api.Actions.Environments.leftover_remove/1,
     ~w(leftover)a, ~w(confirm)a,
     "Removes a temporary folder or a machine that belongs to no environment"},
    {:environment_image_remove, &Koba.Api.Actions.Environments.image_remove/1, ~w(image)a,
     ~w(confirm)a,
     "Removes the prepared image of a repository. Koba builds it again when a step needs it"},
    {:environment_settings, &Koba.Api.Actions.Environments.settings/1, [],
     ~w(checks memory_reserve disk_reserve idle)a,
     "Sets if the check programs of a ticket run in a machine, the free memory and disk that stay, and the idle time until a machine sleeps"},
    {:computer_recovery_end, &Places.recovery_end/1, ~w(computer)a, [],
     "Ends the record of a recovery that has a start and no end. It starts no repair"},
    {:draft_keep, &Koba.Api.Actions.Stalls.keep/1, ~w(item)a, [],
     "Keeps a stale draft of a ticket for later, so its time starts again. It writes to no tracker"},
    {:draft_discard, &Koba.Api.Actions.Stalls.discard/1, ~w(item)a, [],
     "Discards a stale draft of a ticket. A ticket in a tracker stays"},
    {:memory_correct, &Koba.Api.Actions.Memory.correct/1, ~w(fact text)a, [],
     "Corrects the text of a fact that Koba remembers about a repository"},
    {:memory_delete, &Koba.Api.Actions.Memory.delete/1, ~w(fact)a, [],
     "Deletes a fact that Koba remembers. No later step gets it"},
    {:fields_run, &Koba.Api.Actions.Outbox.fields_run/1, ~w(repository)a, ~w(confirm)a,
     "Lists the missing types and assignees of the issues of a repository. Without confirm it is a dry run. After the first accepted run, the sure changes go to GitHub by themselves"},
    {:outbox_send, &Koba.Api.Actions.Outbox.send_now/1, [], [],
     "Sends the writes of the outbox that wait, now. They go to a tracker or to a remote of Git"},
    {:outbox_end, &Koba.Api.Actions.Outbox.finish/1, ~w(item)a, [],
     "Ends an entry of the outbox that is stuck or that waits. Koba then sends it no more"},
    {:outbox_again, &Koba.Api.Actions.Outbox.again/1, ~w(item)a, [],
     "Puts a blocked entry of the outbox back in the queue"}
  ]

  # The pages of a server also permit these.
  @server ~w(read_tickets notification_done notifications_done computer_add computer_read computer_remove)a

  # A person changes an account, with the session and the passkey of that person (#57).
  @account "Only a signed-in person changes a passkey, a recovery code, a session, or an account."
  @accounts ~w(account/add-passkey account/passkey-created account/remove-passkey account/new-recovery
               account/end-session accounts/invite-person accounts/new-invite accounts/passkey-used
               accounts/revoke-invite accounts/answer accounts/remove-person accounts/projects
               accounts/remove-account)

  # No action does these. A new action needs its own decision about what a program can do.
  @no_action "No action does this. The owner does it on the page."
  @pages_only ~w(board/accept board/leave-out board/rest board/take-back board/show-again board/rules
                 day/ticket day/confirm day/stop dependabot/deliver dependencies/read projects/read security/read
                 fields/accept fields/back fields/leave inbox/add-source inbox/remove-source inbox/turn-source
                 inbox/read inbox/add-rule inbox/remove-rule inbox/route inbox/dismiss inbox/restore inbox/draft
                 inbox/ticket memory/add memory/restore projects/run projects/settle projects/thread
                 releases/demo-remove releases/fault-remove runs_review/settings sandbox/start
                 settings/group-create settings/group-change settings/group-delete settings/schedule
                 simulator/reset task/choice-submit task/choice-reset task/focus-run task/publish-mode
                 ticket/walkthrough-gap triage/dry-run triage/rule triage/draft triage/again notice/notify-by
                 work/work-reverse work/work-tab-show work/work-tab-stop work/work-tabs-close)

  @with_reason %{
    "work/work-accept" => "An agent with the key could accept the questions about its own work.",
    "work/work-change-answer" =>
      "An agent must not change the answer of the owner about a control file.",
    "work/work-key" => "A key can answer a question of Claude Code about a permission.",
    "work/work-trust" => "Only a person can trust the files of a repository.",
    "work/work-push" => "Only a person can permit a push. The action stop_push takes it away.",
    "models/save-profile" => "A profile gives an agent an account and a budget.",
    "models/save-policy" => "A policy gives an agent an account and a budget.",
    "models/setup-local" => "A profile gives an agent an account and a budget.",
    "models/disable-policy" => "It removes the limits of an agent.",
    "models/paid-rules" => "Only a person can permit a paid API key or a paid profile."
  }

  @only_page @with_reason
             |> Map.merge(Map.new(@accounts, &{&1, @account}))
             |> Map.merge(Map.new(@pages_only, &{&1, @no_action}))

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
