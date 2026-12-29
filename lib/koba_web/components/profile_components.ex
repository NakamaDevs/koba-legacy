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
          Only Claude Code with its default account can run a step here.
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
  defp pairs(values), do: Enum.map(values, &{&1, &1})
  defp adapter(id), do: List.keyfind(Profile.adapters(), id, 0) |> elem(1)

  defp node_name(nodes, node),
    do: List.keyfind(nodes, node, 0, {node, "Unknown computer"}) |> elem(1)
end
