defmodule KobaWeb.ProfileComponents do
  @moduledoc "Local profile settings and an inspection of the next model attempt."
  use KobaWeb, :html

  alias Koba.Work.{Models, Profile}

  @select "h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
  @actions [{"claude", "Model step"}, {"fix", "Correction"}, {"inspect", "Inspection"}]

  attr :settings, :map, required: true
  attr :editing, :map, required: true
  attr :nodes, :list, required: true
  attr :repositories, :list, required: true
  attr :selected_repository, :string, required: true
  attr :unknown_repository?, :boolean, required: true
  attr :local_offer, :map, required: true
  attr :preview, :map, required: true

  def profiles(assigns) do
    assigns =
      assign(assigns,
        profiles: assigns.settings.profiles |> Map.values() |> Enum.sort_by(& &1["id"]),
        profile: assigns.editing || %{},
        actions: @actions,
        adapters: Profile.adapters(),
        models: Models.names() ++ ["default"]
      )

    ~H"""
    <.card id="agent-profiles">
      <.card_header>
        <.card_title class="text-lg">Agent profiles</.card_title>
        <.card_description>
          Only the workspace policy activates profiles. Koba checks recent results on the selected computer.
          Claude Code and Codex can run a step here, each with its default account and its own sign-in.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-5">
        <p
          :if={@unknown_repository?}
          id="profile-repository-error"
          role="alert"
          class="text-sm text-destructive"
        >
          This repository is outside the current configuration. Choose a repository to inspect a step.
        </p>
        <details id="provider-support" open={@profiles == []} class="space-y-2 text-sm">
          <summary class="cursor-pointer font-medium">Support on this computer</summary>
          <ul class="space-y-1">
            <li :for={{id, name, message} <- @local_offer.providers} id={"provider-" <> id}>
              <span class="font-medium">{name}</span> · {message}
            </li>
          </ul>
        </details>
        <form
          :if={@local_offer.models != []}
          id="local-profile"
          phx-submit="setup-local"
          class="space-y-3"
        >
          <p class="text-sm wrap-anywhere">
            Use Claude Code for {@selected_repository} with the default account.
            This workspace policy covers all configured repositories.
          </p>
          <p class="text-sm">
            Model steps, corrections and inspection. Resume with the same model.
            Reserve {@local_offer.reserve} cents per attempt.
            A step with a different model setting will wait.
          </p>
          <div class="grid gap-3 sm:grid-cols-2">
            <.options
              name="setup[model]"
              label="Verified model"
              options={pairs(@local_offer.models)}
              value={hd(@local_offer.models)}
            />
            <label class="space-y-1 text-sm">
              Ticket budget in cents
              <.input
                name="setup[budget]"
                type="number"
                min={@local_offer.reserve}
                max="1000000"
                required
              />
            </label>
          </div>
          <.button type="submit" size="sm">Save profile and workspace policy</.button>
        </form>
        <ul :if={@profiles != []} class="divide-y text-sm">
          <li
            :for={item <- @profiles}
            data-profile={item["id"]}
            class="flex flex-wrap items-center justify-between gap-2 py-3"
          >
            <div class="min-w-0 wrap-anywhere">
              <p class="font-medium">{item["id"]} · {adapter(item["adapter"])}</p>
              <p class="text-muted-foreground">
                {node_name(@nodes, item["node"])} · {item["account"]} · {Enum.join(
                  item["models"],
                  ", "
                )}
              </p>
              <p class="text-muted-foreground">
                {item["reserve"]} cents per attempt · {if item["resume"] == "same",
                  do: "Resume on this profile",
                  else: "No resume"}
              </p>
            </div>
            <.button size="sm" variant="outline" phx-click="edit-profile" phx-value-id={item["id"]}>Edit</.button>
          </li>
        </ul>
        <form id="profile-form" phx-submit="save-profile" class="space-y-4">
          <h3 class="font-medium">{if @editing, do: "Edit profile", else: "New profile"}</h3>
          <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
            <label class="space-y-1 text-sm">
              ID
              <.input
                id="profile-id"
                name="profile[id]"
                value={@profile["id"]}
                maxlength="32"
                required
                readonly={@editing != nil}
              />
            </label>
            <.options
              name="profile[adapter]"
              label="Adapter"
              options={@adapters}
              value={@profile["adapter"]}
            />
            <.options
              name="profile[account]"
              label="Account reference"
              options={pairs(Profile.accounts())}
              value={@profile["account"]}
            />
            <.options name="profile[node]" label="Computer" options={@nodes} value={@profile["node"]} />
            <label class="space-y-1 text-sm">
              Reserve per attempt, in cents
              <.input
                type="number"
                name="profile[reserve]"
                value={@profile["reserve"]}
                min="1"
                max="1000000"
                required
              />
            </label>
            <.options
              name="profile[resume]"
              label="Resume"
              options={[{"never", "Never"}, {"same", "Same profile and model"}]}
              value={@profile["resume"]}
            />
            <.options
              name="profile[billing]"
              label="Billing"
              options={[{"subscription", "Subscription"}, {"paid", "Paid API key"}]}
              value={@profile["billing"] || "subscription"}
            />
          </div>
          <p class="text-xs text-muted-foreground">
            Use Claude aliases for Claude Code. Select default for the other adapters. Never enter a key.
          </p>
          <.choices
            name="profile[models][]"
            label="Permitted models"
            options={pairs(@models)}
            values={@profile["models"] || []}
          />
          <.choices
            name="profile[actions][]"
            label="Actions"
            options={@actions}
            values={@profile["actions"] || []}
          />
          <div class="flex gap-2">
            <.button type="submit" size="sm">Save profile</.button>
            <.button :if={@editing} type="button" size="sm" variant="outline" phx-click="new-profile">Cancel</.button>
          </div>
        </form>
        <div :if={@profiles != []} class="space-y-4 border-t pt-4">
          <h3 class="font-medium">Policy and ticket budget</h3>
          <p class="text-sm text-muted-foreground">
            Select workspace profiles first. A repository can use fewer profiles and a smaller budget.
            The reserve limits new starts. A model can report a higher cost after a turn.
          </p>
          <ul :if={@settings.policies != %{}} class="divide-y">
            <li
              :for={{scope, policy} <- @settings.policies}
              class="flex flex-wrap items-center justify-between gap-2 py-2 text-sm"
            >
              <span class="wrap-anywhere">{if scope == "", do: "Workspace", else: scope} · {Enum.join(
                policy["ids"],
                ", "
              )} · {policy["budget"]} cents</span>
              <.button size="sm" variant="outline" phx-click="disable-policy" phx-value-scope={scope}>
                {if scope == "", do: "Return to step settings", else: "Use workspace policy"}
              </.button>
            </li>
          </ul>
          <form id="profile-policy" phx-submit="save-policy" class="space-y-3">
            <div class="grid gap-3 sm:grid-cols-2">
              <.options
                name="policy[scope]"
                label="Scope"
                options={[{"", "Workspace"} | pairs(@repositories)]}
                value={nil}
              />
              <label class="space-y-1 text-sm">
                Ticket budget, in cents
                <.input name="policy[budget]" type="number" min="1" max="1000000" required />
              </label>
            </div>
            <.choices
              name="policy[ids][]"
              label="Allowed profiles, in this order"
              options={pairs(Enum.map(@profiles, & &1["id"]))}
              values={[]}
            />
            <.button type="submit" size="sm">Save policy</.button>
          </form>
        </div>
        <div :if={@profiles != []} class="space-y-4 border-t pt-4">
          <h3 class="font-medium">Preview a step</h3>
          <form id="profile-preview" phx-submit="preview" class="space-y-3">
            <div class="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
              <.options
                name="request[repository]"
                label="Repository"
                options={[{"", "Choose a repository"} | pairs(@repositories)]}
                value={@selected_repository || ""}
              />
              <label class="space-y-1 text-sm">
                Ticket <.input name="request[number]" maxlength="30" required />
              </label>
              <.options name="request[node]" label="Computer" options={@nodes} value="local" />
              <.options name="request[kind]" label="Action" options={@actions} value="claude" />
              <.options
                name="request[step]"
                label="Step"
                options={for(n <- 1..20, do: {to_string(n), to_string(n)})}
                value={nil}
              />
            </div>
            <.button type="submit" size="sm" variant="outline">Inspect choice</.button>
          </form>
          <div :if={@preview} class="space-y-3 text-sm" aria-live="polite">
            <p id="profile-choice" class="font-medium">
              <%= cond do %>
                <% !@preview.active -> %>
                  Koba uses the step settings.
                <% @preview.choice -> %>
                  {@preview.choice.id} · {@preview.choice.model} · {status(@preview.choice.status)}
                <% true -> %>
                  No eligible profile
              <% end %>
            </p>
            <p :if={@preview.active}>
              {max(0, @preview.budget - @preview.used)} of {@preview.budget} cents left.
              This preview reserves nothing.
            </p>
            <ul class="divide-y">
              <li
                :for={row <- @preview.rows}
                data-exclusion={row.id}
                class="space-y-1 py-2 wrap-anywhere"
              >
                <p class="font-medium">{row.id} · {status(row.status)} · {row.reserve} cents</p>
                <p :if={row.at} class="text-muted-foreground">
                  Last result {DateTime.to_iso8601(row.at)}
                </p>
                <p :for={reason <- row.reasons} class="text-muted-foreground">{reason}</p>
                <p :if={row.reasons == [] && row.id != @preview.choice.id}>
                  Another profile comes first.
                </p>
                <p :if={row.status == :manual && row.reasons == []}>
                  Open the editor yourself. Koba sends no command.
                </p>
              </li>
            </ul>
          </div>
        </div>
      </.card_content>
    </.card>
    """
  end

  attr :rows, :list, required: true
  attr :setting, :map, required: true
  attr :profiles, :list, required: true
  attr :paid_keys, :list, required: true
  attr :workload, :list, required: true
  attr :allowed?, :boolean, required: true

  @doc "The subscriptions of the owner, the rule for paid keys, and the choice for each kind of step."
  def subscriptions(assigns) do
    assigns =
      assign(assigns,
        uses: [{"claude", "Work of a step"}, {"fix", "Correction"}, {"review", "Review"}],
        ids: Enum.map(assigns.profiles, &{&1["id"], &1["id"]})
      )

    ~H"""
    <.card id="subscriptions">
      <.card_header>
        <.card_title class="text-lg">Subscriptions</.card_title>
        <.card_description>
          What each subscription said about its limit, and the steps of the last 7 days. Koba reads only the
          words of the programs, and never a sign-in. "Not known" means that the program gave no number.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-5">
        <p
          :if={@paid_keys != [] and not @setting.paid_keys}
          id="paid-keys-found"
          role="status"
          class="rounded-md border border-amber-300 bg-amber-50 p-3 text-sm dark:border-amber-700 dark:bg-amber-950"
        >
          Koba has {Enum.join(@paid_keys, ", ")} in its environment. No step uses a paid key: Koba takes these
          names out before each step starts.
        </p>
        <div class="overflow-x-auto">
          <.table>
            <.table_header>
              <.table_row>
                <.table_head>Subscription</.table_head>
                <.table_head>Limit</.table_head>
                <.table_head class="text-right">Used</.table_head>
                <.table_head class="text-right">Left</.table_head>
                <.table_head>Next reset</.table_head>
                <.table_head class="text-right">Steps</.table_head>
                <.table_head class="text-right">Tokens in / out</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row
                :for={row <- @rows}
                id={"subscription-" <> sub_dom(row.id)}
                class="tabular-nums"
              >
                <.table_cell class="min-w-40">
                  <p class="font-medium">{adapter(row.adapter)}</p>
                  <p class="text-xs text-muted-foreground">{row.account} · {row.node}</p>
                </.table_cell>
                <.table_cell>{limit_text(row)}</.table_cell>
                <.table_cell class="text-right">{sub_percent(row.used_percent)}</.table_cell>
                <.table_cell class="text-right">{sub_percent(row.left_percent)}</.table_cell>
                <.table_cell class="whitespace-nowrap">
                  {if row.resets_at, do: Koba.Tasks.clock(row.resets_at), else: "Not known"}
                </.table_cell>
                <.table_cell class="text-right">
                  <span title={steps_title(row.by_step)}>{row.steps}</span>
                </.table_cell>
                <.table_cell class="text-right whitespace-nowrap">
                  {sub_number(row.tokens_in)} / {sub_number(row.tokens_out)}
                </.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </div>

        <form id="paid-rules" phx-change="paid-rules" class="space-y-2 text-sm">
          <label class="flex items-start gap-2">
            <input type="hidden" name="paid[keys]" value="false" />
            <input
              type="checkbox"
              name="paid[keys]"
              value="true"
              checked={@setting.paid_keys}
              disabled={!@allowed?}
              class="mt-1"
            />
            <span>
              Permit paid API keys
              <span class="block text-xs text-muted-foreground">
                Off: a step never uses ANTHROPIC_API_KEY or OPENAI_API_KEY, and a profile with a paid key
                does not start. On: each token of such a step has a price.
              </span>
            </span>
          </label>
          <label class="flex items-start gap-2">
            <input type="hidden" name="paid[fallback]" value="false" />
            <input
              type="checkbox"
              name="paid[fallback]"
              value="true"
              checked={@setting.paid_fallback}
              disabled={!@allowed?}
              class="mt-1"
            />
            <span>
              Use a paid profile when a subscription is at its limit
              <span class="block text-xs text-muted-foreground">
                Off: at a limit, Koba uses only another subscription, or it waits for the reset.
              </span>
            </span>
          </label>
        </form>

        <div :if={@profiles != []} class="space-y-3 border-t pt-4">
          <h3 class="font-medium">Choice for each kind of step</h3>
          <p class="text-sm text-muted-foreground">
            The first choice does the step. At a limit, the second choice takes the step with a handoff, or
            the step waits for the reset. The review can use another profile than the work.
          </p>
          <form
            :for={{use, label} <- @uses}
            id={"choice-" <> use}
            phx-submit="save-choice"
            class="grid items-end gap-3 sm:grid-cols-[1fr_1fr_1fr_auto]"
          >
            <input type="hidden" name="choice[use]" value={use} />
            <p class="text-sm font-medium">{label}</p>
            <.options
              name="choice[first]"
              label="First choice"
              options={[{"", "Order of the policy"} | @ids]}
              value={(@setting.choices[use] || %{})["first"] || ""}
            />
            <.options
              name="choice[second]"
              label="Second choice"
              options={[{"", "Order of the policy"}, {"wait", "Wait for the reset"} | @ids]}
              value={(@setting.choices[use] || %{})["second"] || ""}
            />
            <.button :if={@allowed?} type="submit" size="sm" variant="outline">Save</.button>
          </form>
        </div>

        <details :if={@workload != []} id="workload" class="space-y-2 border-t pt-4 text-sm">
          <summary class="cursor-pointer font-medium">What each kind of step usually takes</summary>
          <p class="text-muted-foreground">
            From the newest attempts on this computer. Koba reserves this memory and disk space before one
            more heavy step starts.
          </p>
          <ul class="space-y-1 tabular-nums">
            <li :for={row <- @workload} id={"workload-#{row.step}-#{row.kind}"}>
              Step {row.step} ({row.kind}): {sub_span(row.seconds)}, memory {sub_mib(row.memory)}, disk {sub_mib(
                row.disk
              )}, from {row.samples} attempts
            </li>
          </ul>
        </details>
      </.card_content>
    </.card>
    """
  end

  defp sub_dom(id), do: String.replace(id, ~r/[^A-Za-z0-9_-]/, "-")
  defp sub_percent(nil), do: "Not known"
  defp sub_percent(value), do: "#{value}%"
  defp sub_number(nil), do: "Not known"
  defp sub_number(value), do: Integer.to_string(value)
  defp sub_mib(nil), do: "not known"
  defp sub_mib(value), do: "#{value} MiB"
  defp sub_span(seconds) when seconds >= 120, do: "#{div(seconds, 60)} min"
  defp sub_span(seconds), do: "#{seconds} s"

  defp limit_text(%{limited: true}), do: "At its limit"
  defp limit_text(%{status: nil}), do: "Not known"
  defp limit_text(%{status: "allowed"}), do: "Not at a limit"
  defp limit_text(%{status: "allowed_warning"}), do: "Near its limit"
  defp limit_text(%{status: "rejected"}), do: "Was at its limit. The reset time is past"
  defp limit_text(%{status: status}), do: status

  defp steps_title(by_step),
    do: Enum.map_join(by_step, ", ", &"step #{&1.step}: #{&1.attempts}")

  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :options, :list, required: true
  attr :value, :any, required: true

  defp options(assigns) do
    assigns = assign(assigns, :select, @select)

    ~H"""
    <label class="space-y-1 text-sm">
      {@label}
      <select class={@select} name={@name}>
        <option :for={{id, text} <- @options} value={id} selected={id == @value}>{text}</option>
      </select>
    </label>
    """
  end

  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :options, :list, required: true
  attr :values, :list, required: true

  defp choices(assigns) do
    ~H"""
    <fieldset class="space-y-2 text-sm">
      <legend class="font-medium">{@label}</legend>
      <div class="flex flex-wrap gap-x-4 gap-y-2">
        <label :for={{id, text} <- @options} class="flex items-center gap-2">
          <input type="checkbox" name={@name} value={id} checked={id in @values} class="size-4" />
          {text}
        </label>
      </div>
    </fieldset>
    """
  end

  defp status(:cli), do: "Supported CLI"
  defp status(:manual), do: "Manual editor"
  defp status(:missing_access), do: "Missing access"
  defp status(:unknown), do: "Unknown support"
  defp status(:paid), do: "Paid API key"
  defp pairs(values), do: Enum.map(values, &{&1, &1})
  defp adapter(id), do: List.keyfind(Profile.adapters(), id, 0) |> elem(1)

  defp node_name(nodes, node),
    do: List.keyfind(nodes, node, 0, {node, "Unknown computer"}) |> elem(1)
end
