defmodule KobaWeb.ModelsLive do
  @moduledoc "The model of each step, and what each model costs. See `docs/specs/k50-model-of-a-step.md`."
  use KobaWeb, :live_view

  alias Koba.Work
  alias Koba.Work.Models

  @select "h-9 w-full rounded-md border border-input bg-background px-3 text-sm"

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Models",
       setting: Work.setting(),
       places: Models.places(),
       rows: Models.report(),
       select: @select
     )}
  end

  @impl true
  def handle_event(_event, _params, %{assigns: %{work: %{allowed?: false}}} = socket) do
    text =
      KobaWeb.WorkHook.refusal(
        socket.assigns.work,
        "Koba does not know you, so it changes nothing"
      )

    {:noreply, put_flash(socket, :error, text)}
  end

  def handle_event("save", %{"models" => %{} = models} = params, socket) do
    case Models.save(models, params["short_reviews"] == "true") do
      :ok ->
        {:noreply, socket |> assign(setting: Work.setting()) |> put_flash(:info, "Saved")}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  attr :key, :string, required: true
  attr :label, :string, required: true
  attr :models, :map, required: true
  attr :select, :string, required: true
  slot :inner_block

  defp model(assigns) do
    ~H"""
    <div class="grid items-center gap-x-4 gap-y-1 py-3 text-sm sm:grid-cols-[1fr_14rem]">
      <label for={"model-#{@key}"}>
        <span class="font-medium">{@label}</span>
        <span class="block text-xs text-muted-foreground">{render_slot(@inner_block)}</span>
      </label>
      <select id={"model-#{@key}"} name={"models[#{@key}]"} class={@select}>
        <option value="">Default of Claude Code</option>
        <option :for={name <- Models.names()} value={name} selected={@models[@key] == name}>
          {name}
        </option>
      </select>
    </div>
    """
  end

  defp time(seconds) when seconds >= 3600,
    do: "#{div(seconds, 3600)} h #{seconds |> rem(3600) |> div(60)} min"

  defp time(seconds) when seconds >= 60, do: "#{div(seconds, 60)} min"
  defp time(seconds), do: "#{seconds} s"

  defp dollars(cost), do: "$" <> :erlang.float_to_binary(cost * 1.0, decimals: 2)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} work={@work}>
      <div>
        <h1 class="text-2xl font-semibold tracking-tight">Models</h1>
        <p class="text-sm text-muted-foreground">
          The model of Claude for each step, and what each one costs.
        </p>
      </div>

      <.no_work_here :if={@work.server?} />

      <.card :if={!@work.server?} id="models">
        <.card_header>
          <.card_title class="text-lg">Model of each step</.card_title>
          <.card_description>
            A change applies to the next try of a step, in all repositories. A run that works now keeps
            its model for the current try.
          </.card_description>
        </.card_header>
        <.card_content>
          <form id="models-form" phx-submit="save" class="space-y-4">
            <div class="divide-y">
              <.model
                :for={place <- @places}
                key={place.key}
                label={place.name}
                models={@setting.models}
                select={@select}
              >
                <span :if={place.simple?}>A simple step. Try a cheaper model here first.</span>
              </.model>
            </div>
            <div class="border-t">
              <.model
                key="better"
                label="After a failure"
                models={@setting.models}
                select={@select}
              >
                The next try of a step with its own model uses this one, when the result was not good.
              </.model>
            </div>
            <label class="flex items-start gap-2 text-sm">
              <input
                type="checkbox"
                name="short_reviews"
                value="true"
                checked={@setting.short_reviews}
                class="mt-1"
              />
              <span>
                A later review reads only what changed
                <span class="block text-xs text-muted-foreground">
                  It gets the files that changed after the last review, and the open findings. The first
                  review always reads the full change.
                </span>
              </span>
            </label>
            <.button :if={@work.allowed?} type="submit" size="sm">Save</.button>
          </form>
        </.card_content>
      </.card>

      <.card id="models-report">
        <.card_header>
          <.card_title class="text-lg">Cost of each step and model</.card_title>
          <.card_description :if={@rows == []}>No step with Claude ended yet.</.card_description>
          <.card_description :if={@rows != []}>
            All tries of all runs on this Koba. The cost is at API prices, so with a subscription it is not
            a bill. "Corrected" is a try that ended well, but its result was not good enough later.
          </.card_description>
        </.card_header>
        <.card_content :if={@rows != []} class="overflow-x-auto">
          <.table>
            <.table_header>
              <.table_row>
                <.table_head>Step and model</.table_head>
                <.table_head class="text-right">Runs</.table_head>
                <.table_head class="text-right">Tries</.table_head>
                <.table_head class="text-right">Failed</.table_head>
                <.table_head class="text-right">Corrected</.table_head>
                <.table_head class="text-right">Time</.table_head>
                <.table_head class="text-right">Cost</.table_head>
                <.table_head class="text-right">Cost of a try</.table_head>
              </.table_row>
            </.table_header>
            <.table_body>
              <.table_row
                :for={row <- @rows}
                data-row={"#{row.key} #{row.model}"}
                class="tabular-nums"
              >
                <.table_cell class="min-w-44">
                  <p class="font-medium">{row.name}</p>
                  <p class="text-xs text-muted-foreground">{row.model || "Not known"}</p>
                </.table_cell>
                <.table_cell class="text-right">{row.runs}</.table_cell>
                <.table_cell class="text-right">{row.tries}</.table_cell>
                <.table_cell class="text-right">{row.failed}</.table_cell>
                <.table_cell class="text-right">{row.corrected}</.table_cell>
                <.table_cell class="text-right whitespace-nowrap">{time(row.seconds)}</.table_cell>
                <.table_cell class="text-right">{dollars(row.cost)}</.table_cell>
                <.table_cell class="text-right">{dollars(row.cost / row.tries)}</.table_cell>
              </.table_row>
            </.table_body>
          </.table>
        </.card_content>
      </.card>
    </Layouts.app>
    """
  end
end
