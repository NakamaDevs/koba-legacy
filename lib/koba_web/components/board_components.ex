defmodule KobaWeb.BoardComponents do
  @moduledoc "The parts of the page of a board. `KobaWeb.BoardLive` handles the events."
  use Phoenix.Component
  use SaladUI

  import KobaWeb.CoreComponents, only: [lucide: 1, local_time: 1, plural: 2, task_state: 1]

  alias Koba.Upkeep
  alias Koba.Upkeep.Rules

  @select "h-9 max-w-full rounded-md border border-input bg-background px-2 text-sm"

  @doc "The state of the last job, and what it does now."
  attr :run, :map, required: true
  attr :steps, :list, required: true
  attr :error, :string, required: true, doc: "nil when the last run of the page shows it"

  def board_progress(assigns) do
    ~H"""
    <div id="progress" class="space-y-2 rounded-xl border p-4 text-sm">
      <p class="flex flex-wrap items-center gap-x-3 gap-y-1">
        <.task_state state={@run.state} />
        <span class="text-muted-foreground">Last work: {local_time(@run.started_at)}</span>
      </p>
      <ul :if={@run.state == "running"} class="space-y-1">
        <li :for={{key, name} <- @steps} :if={step = @run.steps[key]} data-step={key}>
          {name}: {step["text"] || step["state"]}
        </li>
      </ul>
      <.alert :if={@error} id="board-error" variant="destructive">
        <.lucide name="lucide-circle-exclamation-point" />
        <.alert_title class="break-words">{@error}</.alert_title>
      </.alert>
    </div>
    """
  end

  attr :preview, :map, required: true
  attr :on, :any, required: true, doc: "the IDs of the selected rows"
  attr :values, :map, required: true
  attr :counts, :list, required: true
  attr :items, :integer, required: true, doc: "how many items change"
  attr :busy?, :boolean, required: true
  attr :act?, :boolean, required: true

  def board_preview(assigns) do
    ~H"""
    <.card id="preview" data-preview={@preview.state}>
      <.card_header>
        <.card_title class="text-lg">Preview</.card_title>
        <.card_description>
          {local_time(@preview.created_at)}. GitHub did not change.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-6">
        <p :if={@preview.rows == []} id="nothing" class="text-sm">
          The board follows its rules. There is nothing to change.
        </p>
        <.missing preview={@preview} />
        <.form
          :if={@preview.rows != []}
          for={%{}}
          id="preview-form"
          phx-change="choose"
          phx-submit="accept"
          class="space-y-6"
        >
          <input type="hidden" name="preview" value={@preview.id} />
          <div class="grid gap-6 sm:grid-cols-2">
            <.counts :for={{field, name, rows} <- @counts} field={field} name={name} rows={rows} />
          </div>
          <div :if={@act?} class="flex flex-wrap gap-2">
            <.button id="select-all" type="button" size="sm" variant="outline" phx-click="all">
              Select all that fill an empty field
            </.button>
            <.button id="select-none" type="button" size="sm" variant="outline" phx-click="none">
              Select none
            </.button>
          </div>
          <ul class="divide-y border-y">
            <li
              :for={rows <- items(@preview.rows)}
              data-item={hd(rows).item["id"]}
              class="space-y-3 py-4"
            >
              <.item_name item={hd(rows).item} />
              <div
                :for={row <- rows}
                id={"row-#{row.id}"}
                data-row={row.key}
                data-sure={to_string(row.sure)}
                data-mark={row.mark}
                class="flex items-start gap-3"
              >
                <input
                  type="checkbox"
                  id={"on-#{row.id}"}
                  name={"rows[#{row.id}][on]"}
                  value="true"
                  checked={row.id in @on}
                  disabled={!@act? or !selectable?(row, @preview.rows, @on, @values)}
                  aria-label={"Change the #{row.field} of ##{row.item["number"]}"}
                  class="mt-2.5 size-4 shrink-0"
                />
                <div class="min-w-0 flex-1 space-y-1 text-sm">
                  <div class="flex flex-wrap items-center gap-x-2 gap-y-1">
                    <span class="w-20 font-medium">{name(row.field)}</span>
                    <span data-before class="text-muted-foreground">{value(row.before)}</span>
                    <.lucide name="lucide-arrow-right" class="size-3.5 text-muted-foreground" />
                    <.new_value row={row} preview={@preview} value={@values[row.id]} act?={@act?} />
                    <.badge variant={if row.sure, do: "secondary", else: "outline"}>
                      {if row.sure, do: "sure", else: "not sure"}
                    </.badge>
                    <.badge :if={row.mark} variant="destructive">{row.mark} a value</.badge>
                    <.badge :if={!row.possible} variant="outline">missing in GitHub</.badge>
                  </div>
                  <p class="text-xs break-words text-muted-foreground">
                    {row.reason}. Rule: <code>{row.rule}</code>
                  </p>
                </div>
              </div>
            </li>
          </ul>
          <div :if={@act?} class="flex flex-wrap items-center gap-2">
            <.button id="accept" type="submit" disabled={@items == 0 or @busy?}>
              <.lucide name="lucide-check" class="mr-1.5 size-4" />
              Change {plural(@items, "item")} on GitHub
            </.button>
            <.button
              id="leave-out"
              type="button"
              variant="outline"
              phx-click="leave-out"
              phx-value-id={@preview.id}
              disabled={@busy?}
            >
              Leave out all
            </.button>
            <p class="basis-full text-xs text-muted-foreground">
              A change that you do not select goes to the list “Left out”. It comes back when its value or the
              rules change.
            </p>
          </div>
          <p :if={!@act?} id="not-allowed" class="text-sm">
            Koba does not know you, so you can only look. Open Koba on its computer, or sign in to Tailscale as
            a person.
          </p>
        </.form>
        <.used_rules preview={@preview} />
      </.card_content>
    </.card>
    """
  end

  # A row that needs another one can be selected only together with it.
  defp selectable?(row, rows, on, values) do
    needed =
      row.needs && Enum.find(rows, &(&1.item["id"] == row.item["id"] and &1.key == row.needs))

    row.possible and (row.field == "assignee" or values[row.id] != "") and
      (needed == nil or (needed.id in on and values[needed.id] == Upkeep.value_text(needed.after)))
  end

  attr :row, :map, required: true
  attr :preview, :map, required: true
  attr :value, :string, required: true
  attr :act?, :boolean, required: true

  defp new_value(assigns) do
    assigns =
      assign(assigns, select: @select, values: Upkeep.values(assigns.preview, assigns.row))

    ~H"""
    <span :if={!@row.possible or @row.field == "assignee"} data-after class="font-medium">
      {value(@row.after)}
    </span>
    <select
      :if={@row.possible and @row.field != "assignee"}
      name={"rows[#{@row.id}][value]"}
      disabled={!@act?}
      aria-label={"New #{@row.field} of ##{@row.item["number"]}"}
      class={@select}
    >
      <option :if={@row.after == nil} value="" selected={@value == ""}>Select a value</option>
      <option :for={name <- @values} value={name} selected={name == @value}>{name}</option>
    </select>
    """
  end

  attr :item, :map, required: true

  defp item_name(assigns) do
    ~H"""
    <p class="flex items-start gap-2 text-sm">
      <.lucide
        name={if @item["kind"] == "pull", do: "lucide-git-pull-request", else: "lucide-circle-dot"}
        class="mt-0.5 size-4 shrink-0 text-muted-foreground"
      />
      <a
        href={@item["url"]}
        target="_blank"
        rel="noopener noreferrer"
        class="min-w-0 font-medium break-words underline-offset-4 hover:underline"
      >#{@item["number"]} {@item["title"]}</a>
    </p>
    """
  end

  attr :field, :string, required: true
  attr :name, :string, required: true
  attr :rows, :list, required: true

  defp counts(assigns) do
    ~H"""
    <table id={"counts-" <> @field} class="w-full self-start text-sm">
      <thead class="text-left text-xs text-muted-foreground">
        <tr>
          <th class="py-1 font-medium">{@name}</th>
          <th class="w-14 py-1 text-right font-medium">Now</th>
          <th class="w-14 py-1 text-right font-medium">After</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={{name, now, new} <- @rows} data-count={name} class="border-t">
          <td class="py-1 break-words">{if name == "", do: "none", else: name}</td>
          <td class="py-1 text-right tabular-nums">{now}</td>
          <td class={["py-1 text-right tabular-nums", now != new && "font-semibold"]}>{new}</td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr :preview, :map, required: true

  defp missing(assigns) do
    ~H"""
    <.alert :if={@preview.missing != []} id="missing">
      <.lucide name="lucide-triangle-exclamation-point" />
      <.alert_title>Missing in GitHub</.alert_title>
      <.alert_description>
        The rules name these values, and GitHub does not have them. Koba does not make them.
        <ul class="mt-1 list-disc pl-5">
          <li :for={one <- @preview.missing} data-missing={one["name"]}>
            {name(one["field"])}: {one["name"]}
          </li>
        </ul>
      </.alert_description>
    </.alert>
    <p :if={@preview.off_board != []} id="off-board" class="text-sm break-words">
      Not on the board, and Koba does not add them: {Enum.map_join(
        @preview.off_board,
        ", ",
        &"##{&1}"
      )}.
    </p>
    """
  end

  attr :preview, :map, required: true

  defp used_rules(assigns) do
    ~H"""
    <details
      id={"rules-of-#{@preview.id}"}
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}
    >
      <summary class="cursor-pointer text-sm font-medium">The rules that Koba used</summary>
      <pre class="mt-2 max-h-96 overflow-auto rounded-lg bg-muted p-3 text-xs" phx-no-format>{Rules.encode(@preview.rules)}</pre>
    </details>
    """
  end

  attr :preview, :map, required: true
  attr :busy?, :boolean, required: true
  attr :act?, :boolean, required: true

  def board_run(assigns) do
    ~H"""
    <.card id="last-run" data-run={@preview.state} data-back={@preview.back}>
      <.card_header>
        <.card_title class="text-lg">Last run</.card_title>
        <.card_description>{board_report(@preview)}</.card_description>
      </.card_header>
      <.card_content>
        <.board_result preview={@preview} busy?={@busy?} act?={@act?} />
      </.card_content>
    </.card>
    """
  end

  @doc "The counts of the results in words."
  def board_report(preview) do
    counts = preview.rows |> Enum.map(&words(&1, preview)) |> Enum.frequencies()

    order = [
      "taken back",
      "changed",
      "working",
      "no answer",
      "failed",
      "skipped",
      "not started",
      "left out"
    ]

    for(word <- order, count = counts[word], do: "#{count} #{word}") |> Enum.join(", ")
  end

  defp words(%{back: "back"}, _preview), do: "taken back"

  defp words(row, preview) do
    case row.state do
      "working" -> if preview.state == "running", do: "working", else: "no answer"
      "accepted" -> "not started"
      state -> String.replace(state, "_", " ")
    end
  end

  @colors %{
    "changed" => "text-emerald-700 dark:text-emerald-400",
    "failed" => "text-red-700 dark:text-red-400",
    "no answer" => "text-red-700 dark:text-red-400",
    "skipped" => "text-amber-700 dark:text-amber-400"
  }

  attr :preview, :map, required: true
  attr :busy?, :boolean, required: true
  attr :act?, :boolean, required: true

  def board_result(assigns) do
    assigns =
      assign(assigns,
        colors: @colors,
        rows: Enum.reject(assigns.preview.rows, &(&1.state == "left_out"))
      )

    ~H"""
    <div class="space-y-5">
      <.alert :if={@preview.error} data-stopped variant="destructive">
        <.lucide name="lucide-circle-exclamation-point" />
        <.alert_title class="break-words">{@preview.error}</.alert_title>
      </.alert>
      <ul class="divide-y border-y">
        <li :for={rows <- items(@rows)} class="space-y-2 py-3">
          <.item_name item={hd(rows).item} />
          <div
            :for={row <- rows}
            id={"result-#{row.id}"}
            data-result={row.state}
            data-back={row.back}
            class="pl-6 text-sm"
          >
            <p class="flex flex-wrap items-center gap-x-2">
              <span class={["font-medium", @colors[words(row, @preview)]]}>{words(row, @preview)}</span>
              <span>{name(row.field)}: {value(row.before)}</span>
              <.lucide name="lucide-arrow-right" class="size-3.5 text-muted-foreground" />
              <span>{value(row.chosen)}</span>
            </p>
            <p :if={row.note} class="text-xs break-words text-muted-foreground">{row.note}.</p>
            <p :if={row.back_note} class="text-xs break-words text-muted-foreground">
              Take back: {row.back_note}.
            </p>
          </div>
        </li>
      </ul>
      <div :if={@act?} class="flex flex-wrap gap-2">
        <.button
          :if={Upkeep.rest?(@preview)}
          id={"rest-#{@preview.id}"}
          phx-click="rest"
          phx-value-id={@preview.id}
          disabled={@busy?}
        >
          <.lucide name="lucide-play" class="mr-1.5 size-4" /> Do the rest
        </.button>
        <.button
          :if={Upkeep.back?(@preview)}
          id={"take-back-#{@preview.id}"}
          variant="outline"
          phx-click="take-back"
          phx-value-id={@preview.id}
          disabled={@busy?}
        >
          <.lucide name="lucide-undo-2" class="mr-1.5 size-4" /> Take back
        </.button>
      </div>
      <ul class="text-xs text-muted-foreground">
        <li :for={click <- @preview.clicks} data-click={click["what"]}>
          “{click["what"]}”: {click_time(click["at"])}, from {click["from"]}
        </li>
      </ul>
      <.used_rules preview={@preview} />
    </div>
    """
  end

  defp click_time(text) do
    {:ok, time, _} = DateTime.from_iso8601(text)
    local_time(time)
  end

  attr :rows, :list, required: true
  attr :busy?, :boolean, required: true
  attr :act?, :boolean, required: true

  def board_left_out(assigns) do
    ~H"""
    <.card id="left-out">
      <.card_content class="pt-6">
        <details id="left-out-list" phx-mounted={Phoenix.LiveView.JS.ignore_attributes("open")}>
          <summary class="cursor-pointer text-lg font-semibold">Left out ({length(@rows)})</summary>
          <p class="mt-1 text-sm text-muted-foreground">
            A change comes back when its value on GitHub or the rules change. After “Show again”, it is in the next
            preview.
          </p>
          <ul class="mt-3 divide-y border-y">
            <li
              :for={rows <- Enum.chunk_by(@rows, & &1.item_id)}
              data-left-out={hd(rows).item_id}
              class="flex flex-wrap items-start justify-between gap-3 py-3 text-sm"
            >
              <div class="min-w-0 space-y-1">
                <a
                  href={hd(rows).url}
                  target="_blank"
                  rel="noopener noreferrer"
                  class="font-medium break-words underline-offset-4 hover:underline"
                >#{hd(rows).number} {hd(rows).title}</a>
                <p :for={row <- rows} class="text-muted-foreground">
                  {name(row.field)}: {value(row.value)} to {if row.after == nil,
                    do: "no value",
                    else: value(row.after)}
                </p>
              </div>
              <.button
                :if={@act?}
                size="sm"
                variant="outline"
                disabled={@busy?}
                phx-click="show-again"
                phx-value-id={hd(rows).item_id}
                aria-label={"Show ##{hd(rows).number} again"}
              >
                Show again
              </.button>
            </li>
          </ul>
        </details>
      </.card_content>
    </.card>
    """
  end

  attr :own, :map, required: true
  attr :text, :string, required: true, doc: "what the owner wrote, when it has an error"
  attr :error, :string, required: true
  attr :act?, :boolean, required: true

  def board_rules(assigns) do
    ~H"""
    <.card id="rules" data-accepted={to_string(@own.accepted_at != nil)}>
      <.card_header>
        <.card_title class="text-lg">
          {if @own.accepted_at, do: "The rules in this Koba", else: "A draft of the rules"}
        </.card_title>
        <.card_description>
          <%= if @own.accepted_at do %>
            You accepted them on {local_time(@own.accepted_at)}, from {@own.accepted_from}. To keep them, put
            this text in <code>{Rules.file_name()}</code>
            on the default branch. Then only the file counts.
          <% else %>
            The repository has no <code>{Rules.file_name()}</code>. A model wrote this draft from its documents
            and its open items. You can change it. Koba does not write to the repository.
          <% end %>
        </.card_description>
      </.card_header>
      <.card_content>
        <.form for={%{}} id="rules-form" phx-submit="rules" class="space-y-3">
          <.textarea
            id="rules-text"
            name="text"
            value={@text || @own.draft}
            rows="18"
            disabled={!@act?}
            aria-label="The rules as JSON"
            class="font-mono text-xs"
          />
          <p class="text-xs text-muted-foreground">
            <code>text_from</code>
            names the accounts whose titles and texts the model can read. Koba leaves it
            empty in a draft, because only you can decide this.
          </p>
          <p
            :if={@error}
            id="rules-error"
            role="alert"
            class="text-sm break-words text-red-700 dark:text-red-400"
          >
            {@error}
          </p>
          <.button :if={@act?} id="accept-rules" type="submit">Accept the rules</.button>
        </.form>
      </.card_content>
    </.card>
    """
  end

  defp items(rows), do: Enum.chunk_by(rows, & &1.item["id"])

  defp name("milestone"), do: "Milestone"
  defp name("label"), do: "Label"
  defp name("status"), do: "Status"
  defp name("assignee"), do: "Assignee"

  defp value(nil), do: "not known"
  defp value([]), do: "empty"
  defp value(names), do: Enum.join(names, ", ")
end
