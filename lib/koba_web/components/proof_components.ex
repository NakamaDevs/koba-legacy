defmodule KobaWeb.ProofComponents do
  @moduledoc "What the criteria of the specs of a repository have as proof, and what they do not have (#40)."
  use KobaWeb, :html

  alias Koba.Specs.Proof

  @doc """
  The result of `mise run checks:specs` in the folder of the ticket: how many criteria have proof, each
  criterion that is not proven, and the limit of this proof. It never says "certified".
  """
  attr :proof, :map, required: true, doc: "from `Koba.Specs.Proof.read/2`"

  def spec_proof(assigns) do
    ~H"""
    <.card id="spec-proof" role="region" aria-labelledby="spec-proof-title">
      <.card_header>
        <.card_title id="spec-proof-title" class="text-lg">Proof of the criteria</.card_title>
        <.card_description :if={@proof.state == :none} id="spec-proof-none">
          No specs: this repository has no criterion in its specs, so nothing is proven.
        </.card_description>
        <.card_description :if={@proof.state == :unchecked} id="spec-proof-unchecked">
          Not proven: no result of <code>mise run checks:specs</code>
          is in the folder of this repository on this computer, so no criterion has proof here.
        </.card_description>
        <.card_description :if={@proof.state == :checked} id="spec-proof-count">
          {@proof.proven} of {@proof.criteria} criteria of the specs have proof. {if @proof.open == [],
                                                                                     do:
                                                                                       "The check found no criterion without proof.",
                                                                                     else:
                                                                                       "Not proven: #{length(@proof.open)}."}
          <span :if={@proof.at}>Checked: {read_time(@proof.at)}.</span>
        </.card_description>
      </.card_header>
      <.card_content class="space-y-3 text-sm">
        <p
          :if={@proof.state == :checked and !@proof.current?}
          id="spec-proof-old"
          class="text-amber-800 dark:text-amber-300"
        >
          The results were not for the files of that time, so this is not the proof of a release.
        </p>
        <details :if={@proof.state == :checked and @proof.open != []} id="spec-proof-open">
          <summary class="min-h-11 cursor-pointer font-medium">
            What is not proven ({length(@proof.open)})
          </summary>
          <ul class="mt-2 max-h-96 space-y-2 overflow-y-auto">
            <li :for={one <- @proof.open} data-not-proven={one.id} class="wrap-anywhere">
              <span class="font-medium">{one.id}</span> {one.title}
              <span class="block text-muted-foreground">{one.reason}. {one.spec}</span>
            </li>
          </ul>
        </details>
        <p :if={@proof.state != :none} id="spec-proof-note">{Proof.note()}</p>
      </.card_content>
    </.card>
    """
  end
end
