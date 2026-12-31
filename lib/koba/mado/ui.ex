defmodule Koba.Mado.Ui do
  @moduledoc """
  Builds the A2UI v1.0 messages and components of the interface Mado. `docs/mado.md` has the contract.

  A node is `{id, components}`: its own component first, then the components of its children. A text of
  Koba, of a ticket, of an agent, or of a model is always the value of `text` of a `PlainText`. It is never a
  component, a binding, or Markdown.
  """

  alias Koba.Api.Answer

  @version "1.0"
  @basic "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
  @own "https://koba.invalid/catalogs/simple/v1/catalog.json"
  @controls ~r/[\x{0000}-\x{001f}\x{007f}-\x{009f}\x{200b}-\x{200f}\x{2028}-\x{202e}\x{2066}-\x{2069}]/u

  def basic_catalog, do: @basic
  def own_catalog, do: @own

  ## Messages

  def create(surface),
    do: %{
      "version" => @version,
      "createSurface" => %{"surfaceId" => surface, "catalogId" => @basic}
    }

  def delete(surface), do: %{"version" => @version, "deleteSurface" => %{"surfaceId" => surface}}

  def components(surface, {_id, components}) do
    %{
      "version" => @version,
      "updateComponents" => %{"surfaceId" => surface, "components" => components}
    }
  end

  def data(surface, path, value) do
    %{
      "version" => @version,
      "updateDataModel" => %{"surfaceId" => surface, "path" => path, "value" => value}
    }
  end

  ## Texts

  @doc "One line of plain characters with a limit, without a path of this computer."
  def plain(value, limit \\ 400) do
    text =
      value
      |> words()
      |> Answer.clean()
      |> String.replace(@controls, " ")
      |> String.replace(~r/\s+/u, " ")
      |> String.trim()

    if String.length(text) > limit, do: String.slice(text, 0, limit - 1) <> "…", else: text
  end

  defp words(nil), do: ""
  defp words(value) when is_binary(value), do: String.replace_invalid(value)
  defp words(value) when is_atom(value) or is_number(value), do: to_string(value)
  defp words(%DateTime{} = value), do: time(value)
  defp words(%Date{} = value), do: Date.to_iso8601(value)
  defp words(value), do: inspect(value, limit: 20, printable_limit: 400)

  @doc "A time in UTC, to the minute."
  def time(nil), do: ""
  def time(%DateTime{} = time), do: Calendar.strftime(time, "%Y-%m-%d %H:%M UTC")

  @doc "The ID of a component. A2UI v1.0 refuses a hyphen."
  def id(value), do: String.replace(to_string(value), ~r/[^A-Za-z0-9_]/, "_")

  ## Components

  @doc "Tones: heading, title, body, muted, notice, inherit."
  def text(id, value, tone \\ "body", limit \\ 400) do
    leaf(%{
      "id" => id(id),
      "component" => "PlainText",
      "@catalogId" => @own,
      "text" => plain(value, limit),
      "tone" => tone
    })
  end

  def column(id, children), do: parent(id, "Column", children, %{})
  def row(id, children, more \\ %{}), do: parent(id, "Row", children, more)
  def divider(id), do: leaf(%{"id" => id(id), "component" => "Divider"})

  def card(id, {child, components}),
    do: {id(id), [%{"id" => id(id), "component" => "Card", "child" => child} | components]}

  @doc """
  A button. `context` has literal values. `bound` gives a name of the context to a path of the data model
  of the surface.
  """
  def button(id, label, action, context \\ %{}, bound \\ %{}, variant \\ nil) do
    {label_id, label} = text("#{id}_label", plain(label, 60), "inherit")
    paths = Map.new(bound, fn {name, path} -> {name, %{"@path" => path}} end)

    button =
      %{
        "id" => id(id),
        "component" => "Button",
        "child" => label_id,
        "action" => %{"event" => %{"name" => action, "context" => Map.merge(context, paths)}}
      }
      |> put("variant", variant)

    {id(id), [button | label]}
  end

  def field(id, label, path, placeholder \\ nil, variant \\ "shortText") do
    %{
      "id" => id(id),
      "component" => "TextField",
      "label" => plain(label, 200),
      "value" => %{"@path" => path},
      "variant" => variant
    }
    |> put("placeholder", placeholder)
    |> leaf()
  end

  @doc "The step of a run: a bar, the step with its name, and the state."
  def steps(id, step, total, name, state) do
    leaf(%{
      "id" => id(id),
      "component" => "StepProgress",
      "@catalogId" => @own,
      "step" => step,
      "total" => total,
      "label" => plain(name, 60),
      "state" => plain(state, 30)
    })
  end

  @doc "A name and a value on one line."
  def fact(id, name, value, limit \\ 400) do
    {name_id, [name]} = text("#{id}_name", name, "muted")
    {value_id, [value]} = text("#{id}_value", value, "body", limit)

    row(
      id,
      [{name_id, [Map.put(name, "weight", 1)]}, {value_id, [Map.put(value, "weight", 3)]}],
      %{"align" => "start"}
    )
  end

  defp parent(id, component, children, more) do
    children = Enum.reject(List.flatten(children), &(&1 in [nil, false]))

    own =
      Map.merge(more, %{
        "id" => id(id),
        "component" => component,
        "children" => Enum.map(children, &elem(&1, 0))
      })

    {id(id), [own | Enum.flat_map(children, &elem(&1, 1))]}
  end

  defp leaf(component), do: {component["id"], [component]}
  defp put(map, _name, nil), do: map
  defp put(map, name, value), do: Map.put(map, name, value)
end
