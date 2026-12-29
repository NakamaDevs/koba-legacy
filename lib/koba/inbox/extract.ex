defmodule Koba.Inbox.Extract do
  @moduledoc """
  Reads the owner, the severity, the deadline, and the proposed repository from a message. A program does
  this with fixed patterns. No model reads the message, and Koba runs nothing that a message says. See #143.
  """

  @critical ~r/\b(critical|fatal|outage|sev[ -]?1|p0|urgent|data loss)\b/i
  @high ~r/\b(high|error|sev[ -]?2|p1|broken|fails?|failed|down)\b/i
  @medium ~r/\b(medium|warning|sev[ -]?3|p2|slow)\b/i
  @deadline ~r/\b(?:by|due|deadline|before|until)\b[^\n]{0,20}?(\d{4}-\d{2}-\d{2})/i
  @owner ~r/^\s*(?:owner|assignee|assigned to)\s*:\s*@?([\w.-]{1,60})/im
  @repository ~r{\b([A-Za-z0-9][\w.-]*/[A-Za-z0-9][\w.-]*)\b}

  @doc """
  The fields of a message. `repositories` are the ones of the workspace: a name that is not in this list is
  only text.
  """
  def fields(message, repositories) do
    text = "#{message[:title]}\n#{message[:text]}"

    %{
      title: title(message[:title] || message[:text]),
      owner: owner(text) || clean(message[:owner]) || clean(message[:sender]),
      severity: message[:severity] || severity(text),
      deadline: deadline(text),
      repository: repository(text, repositories)
    }
  end

  def severity(text) do
    cond do
      text =~ @critical -> "critical"
      text =~ @high -> "high"
      text =~ @medium -> "medium"
      true -> "low"
    end
  end

  defp deadline(text) do
    with [_, date] <- Regex.run(@deadline, text), {:ok, date} <- Date.from_iso8601(date) do
      date
    else
      _ -> nil
    end
  end

  defp owner(text) do
    case Regex.run(@owner, text) do
      [_, name] -> name
      _ -> nil
    end
  end

  # Only one known repository is a proposal. Two of them are not clear.
  defp repository(text, repositories) do
    known = Map.new(repositories, &{String.downcase(&1), &1})

    found =
      for [_, name] <- Regex.scan(@repository, text),
          real = known[String.downcase(name)],
          uniq: true,
          do: real

    case found do
      [one] -> one
      _ -> nil
    end
  end

  @doc "One line without control characters, with at most 200 characters."
  def title(text) do
    text
    |> to_string()
    |> String.replace(~r/[[:cntrl:]]+/u, " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> String.slice(0, 200)
    |> case do
      "" -> "A message without a title"
      title -> title
    end
  end

  defp clean(nil), do: nil
  defp clean(text), do: text |> title() |> String.slice(0, 60)
end
