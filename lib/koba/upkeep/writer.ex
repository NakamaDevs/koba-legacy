defmodule Koba.Upkeep.Writer do
  @moduledoc """
  Changes one field of one item on GitHub. Only a click of the owner on the page of a board starts this, and
  no other module of the task writes. It has no way to change the state of an item. See
  `docs/specs/k44-keep-the-board-current.md`.
  """

  alias Koba.Upkeep.{Http, Rules}

  @doc """
  Gives the field the value `to`. Both values are lists, and an empty list is an empty field. `names` is from
  `Koba.Upkeep.Source.names/2`. `statuses` has the meanings of `koba.json`.
  """
  def set(item, "milestone", _from, to, names, _statuses) do
    with {:ok, id} <- id(names.milestones, to, "open milestone") do
      if item["kind"] == "issue",
        do:
          write(
            "mutation($id: ID!, $value: ID) { updateIssue(input: {id: $id, milestoneId: $value}) { issue { id } } }",
            %{id: item["id"], value: id}
          ),
        else:
          write(
            "mutation($id: ID!, $value: ID) { updatePullRequest(input: {pullRequestId: $id, milestoneId: $value}) { pullRequest { id } } }",
            %{id: item["id"], value: id}
          )
    end
  end

  def set(item, "label", [], [_] = to, names, _statuses) do
    with {:ok, id} <- id(names.labels, to, "label") do
      write(
        "mutation($id: ID!, $values: [ID!]!) { addLabelsToLabelable(input: {labelableId: $id, labelIds: $values}) { clientMutationId } }",
        %{id: item["id"], values: [id]}
      )
    end
  end

  # Only the way back of a label that this task added.
  def set(item, "label", [_] = from, [], names, _statuses) do
    with {:ok, id} <- id(names.labels, from, "label") do
      write(
        "mutation($id: ID!, $values: [ID!]!) { removeLabelsFromLabelable(input: {labelableId: $id, labelIds: $values}) { clientMutationId } }",
        %{id: item["id"], values: [id]}
      )
    end
  end

  def set(item, "assignee", _from, [], _names, _statuses) do
    write(
      "mutation($id: ID!, $values: [ID!]!) { removeAssigneesFromAssignable(input: {assignableId: $id, assigneeIds: $values}) { clientMutationId } }",
      %{id: item["id"], values: Enum.map(item["assignees"], & &1["id"])}
    )
  end

  # Only the way back. The copy of the item from before has the accounts.
  def set(item, "assignee", [], _to, _names, _statuses) do
    write(
      "mutation($id: ID!, $values: [ID!]!) { addAssigneesToAssignable(input: {assignableId: $id, assigneeIds: $values}) { clientMutationId } }",
      %{id: item["id"], values: Enum.map(item["assignees"], & &1["id"])}
    )
  end

  def set(%{"board_item" => nil}, "status", _from, _to, _names, _statuses),
    do: {:refused, "The item is not on the board"}

  def set(_item, "status", _from, _to, %{board: nil}, _statuses),
    do: {:refused, "The rules name no board"}

  def set(item, "status", _from, [], %{board: board}, _statuses) do
    write(
      "mutation($project: ID!, $item: ID!, $field: ID!) { clearProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field}) { projectV2Item { id } } }",
      %{project: board["id"], item: item["board_item"], field: board["field"]}
    )
  end

  def set(item, "status", _from, [name] = to, %{board: board}, statuses) do
    with false <- Rules.ending?(name, statuses),
         {:ok, id} <- id(board["options"], to, "status") do
      write(
        "mutation($project: ID!, $item: ID!, $field: ID!, $value: String!) { updateProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field, value: {singleSelectOptionId: $value}}) { projectV2Item { id } } }",
        %{project: board["id"], item: item["board_item"], field: board["field"], value: id}
      )
    else
      true -> {:refused, "#{name} means the end of an item, and Koba never sets it"}
      error -> error
    end
  end

  defp id(_known, [], _what), do: {:ok, nil}

  defp id(known, [name], what) do
    case Enum.find(known, &(&1["name"] == name)) ||
           Enum.find(known, &Rules.same?(&1["name"], name)) do
      nil -> {:refused, "GitHub has no #{what} #{name} now"}
      found -> {:ok, found["id"]}
    end
  end

  defp write(mutation, variables) do
    with {:ok, _data} <- Http.write(mutation, variables), do: :ok
  end
end
