defmodule KobaWeb.WalkthroughComponents do
  @moduledoc """
  The walkthrough of a ticket on its page: the data first, then the flow, the two journeys, what we can see,
  and the gaps (#45). `Koba.Walkthrough.Diagram` draws each diagram, and its text is below it.
  """
  use KobaWeb, :html

  alias Koba.Walkthrough.{Diagram, Step}

  attr :walk, :map, required: true, doc: "from `Koba.Walkthrough.Step.read/3`"
  attr :repository, :string, required: true
  attr :act?, :boolean, default: false

  def walkthrough(assigns) do
    assigns = assign(assigns, w: assigns.walk.walkthrough)

    ~H"""
    <.card id="walkthrough">
      <.card_header>
        <.card_title class="text-lg">Walkthrough</.card_title>
        <.card_description>
          How this change works, which data goes where, and what you can see when it runs.
          <span class="[overflow-wrap:anywhere]">File: <code>{@walk.path}</code>.</span>
          Koba did not look for the names again for this page.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-5 text-sm">
        <div
          :if={@w.errors != []}
          id="walkthrough-errors"
          role="alert"
          class="rounded-md border border-rose-500/40 bg-rose-500/10 px-3 py-2"
        >
          <p class="font-medium">This walkthrough is not correct</p>
          <ul class="mt-1 list-disc space-y-0.5 pl-5">
            <li :for={error <- Enum.take(@w.errors, 12)} class="[overflow-wrap:anywhere]">{error}</li>
          </ul>
        </div>

        <p :if={@w.kind == :small} id="walkthrough-small" class="[overflow-wrap:anywhere]">
          {@w.text}
        </p>

        <section :if={@w.sections["short"]} id="walkthrough-short" class="space-y-1">
          <h3 class="font-semibold">In short</h3>
          <p class="whitespace-pre-line [overflow-wrap:anywhere]">{@w.sections["short"]}</p>
        </section>

        <section :if={@w.data != []} id="walkthrough-data" class="space-y-2">
          <h3 class="font-semibold">The data</h3>
          <.rows
            id="walkthrough-data-table"
            columns={~w(Data Where Writer Reader Kept Private)}
            rows={@w.data}
          />
          <p
            :for={text <- outside(@w.sections["data"])}
            class="whitespace-pre-line text-muted-foreground [overflow-wrap:anywhere]"
          >
            {text}
          </p>
        </section>

        <section
          :for={{diagram, index} <- Enum.with_index(@w.diagrams)}
          id={"walkthrough-diagram-#{index}"}
          class="space-y-2"
        >
          <h3 class="font-semibold">{diagram.heading}</h3>
          <p class="text-xs text-muted-foreground">
            {origin_text(diagram.source)}
          </p>
          <div
            :if={diagram.model}
            class="overflow-x-auto rounded-md border bg-background p-3 text-foreground"
          >
            {Phoenix.HTML.raw(Diagram.svg(diagram.model, diagram.heading))}
          </div>
          <p :if={diagram.text} data-diagram-text class="whitespace-pre-line [overflow-wrap:anywhere]">
            {diagram.text}
          </p>
          <details class="text-xs">
            <summary class="cursor-pointer text-muted-foreground transition hover:text-foreground">
              The text of the diagram
            </summary>
            <pre class="mt-1 overflow-x-auto rounded-md bg-muted p-2">{diagram.code}</pre>
          </details>
        </section>

        <section :if={@w.telemetry != []} id="walkthrough-see" class="space-y-2">
          <h3 class="font-semibold">What we can see</h3>
          <.rows
            id="walkthrough-see-table"
            columns={~w(Part Logs Metrics Traces Warnings)}
            rows={@w.telemetry}
          />
        </section>

        <section :if={@w.sections["built"]} id="walkthrough-built" class="space-y-1">
          <h3 class="font-semibold">Planned and built</h3>
          <p class="whitespace-pre-line [overflow-wrap:anywhere]">{@w.sections["built"]}</p>
        </section>

        <section :if={@w.look != []} id="walkthrough-look" class="space-y-1">
          <h3 class="font-semibold">Where to look</h3>
          <ul class="list-disc space-y-0.5 pl-5">
            <li :for={place <- @w.look} class="[overflow-wrap:anywhere]">
              <.link
                :if={place.file && Step.link(@repository, @walk.commit, place.file)}
                href={Step.link(@repository, @walk.commit, place.file)}
                target="_blank"
                rel="noopener noreferrer"
                class="underline underline-offset-4"
              >
                {place.file}
              </.link>
              <code :if={place.file && !Step.link(@repository, @walk.commit, place.file)}>{place.file}</code>
              <span class="text-muted-foreground">{rest(place)}</span>
            </li>
          </ul>
        </section>

        <section :if={@w.kind == :full} id="walkthrough-gaps" class="space-y-2">
          <h3 class="font-semibold">Gaps</h3>
          <p :if={@w.gaps == []} class="text-muted-foreground">
            Each data has a writer and a reader, and each part has telemetry.
          </p>
          <ul :if={@w.gaps != []} class="divide-y border-y">
            <li
              :for={{gap, index} <- Enum.with_index(@w.gaps)}
              id={"walkthrough-gap-#{index}"}
              class="flex flex-wrap items-center justify-between gap-2 py-2"
            >
              <span class="min-w-0 [overflow-wrap:anywhere]">{gap.text}</span>
              <.button
                :if={@act?}
                id={"walkthrough-gap-ticket-#{index}"}
                variant="outline"
                size="sm"
                phx-click="walkthrough-gap"
                phx-value-index={index}
              >
                <.lucide name="lucide-file-plus" class="mr-1.5 size-3.5" /> Make a draft of a ticket
              </.button>
            </li>
          </ul>
        </section>
      </.card_content>
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :columns, :list, required: true
  attr :rows, :list, required: true

  defp rows(assigns) do
    ~H"""
    <div class="overflow-x-auto rounded-md border">
      <table id={@id} class="w-full min-w-[36rem] text-left text-xs">
        <thead class="bg-muted/50">
          <tr>
            <th :for={column <- @columns} scope="col" class="px-2 py-1.5 font-medium">{column}</th>
          </tr>
        </thead>
        <tbody class="divide-y">
          <tr :for={row <- @rows}>
            <td :for={column <- @columns} class="px-2 py-1.5 align-top [overflow-wrap:anywhere]">
              {row[String.downcase(column)]}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  # The lines of a part that are not of its table, for example what changed in the database.
  defp outside(nil), do: []

  defp outside(text) do
    text
    |> String.split("\n")
    |> Enum.reject(&String.starts_with?(String.trim(&1), "|"))
    |> Enum.join("\n")
    |> String.trim()
    |> case do
      "" -> []
      rest -> [rest]
    end
  end

  defp origin_text("a recorded run"), do: "From a recorded run with test data."
  defp origin_text("the code"), do: "Only from a read of the code. No run recorded it."
  defp origin_text(_), do: "The walkthrough does not say where this diagram comes from."

  defp rest(%{file: nil, text: text}), do: text

  defp rest(%{file: file, text: text}),
    do: text |> String.replace("`file:#{file}`", "") |> String.trim()
end
