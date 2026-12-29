defmodule Koba.Projects.Drafts do
  @moduledoc """
  Makes a draft of a ticket in the planner, without a model. The owner reads it on the page Plan, and adds it
  to a tracker there. Koba writes nothing outside its own database here.
  """

  alias Koba.Planner.{Item, Plan}
  alias Koba.Repo

  @doc "Gives the plan that has the draft. `prompt` says where the draft comes from."
  def add(repository, prompt, title, spec, plan \\ "## Plan\n\nA person does this by hand.") do
    {:ok, plan} =
      Repo.transaction(fn ->
        saved =
          Repo.insert!(%Plan{
            repository: repository,
            prompt: prompt,
            state: "ready",
            message: "Koba made this draft from a page. No model wrote it.",
            created_at: DateTime.utc_now(:second)
          })

        Repo.insert!(%Item{
          plan_id: saved.id,
          position: 1,
          title: String.slice(title, 0, 200),
          spec: spec,
          plan_text: plan
        })

        saved
      end)

    Phoenix.PubSub.broadcast(Koba.PubSub, "plans", :plans_changed)
    plan
  end
end
