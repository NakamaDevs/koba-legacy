defmodule Koba.Analytics.Health do
  @moduledoc """
  The reads of the health pages that the projects name in `koba.json` (#145).

  A read is one GET of one page. It says if the application answers, and it is not a delivery fact: the
  reads are in their own table of the analytics file. The file has no address, only a short hash of it.
  A project with a health page and without a read has the result "not known". When no project names a
  health page, Koba makes no read and no table, and the page says so.
  Koba has no read of a user-visible check, so that result is always "not known".
  """
  alias Koba.Analytics.Store

  @max_pages 50
  @timeout 5_000

  @doc "The health pages of the projects: the repository, the address and the name of the page in the file."
  def targets do
    for %{"repository" => repository, "health" => [_ | _] = pages} <-
          Koba.Workspace.config()["repositories"],
        address <- pages,
        is_binary(address),
        do: %{repository: repository, address: address, page: page(address)}
  end

  @doc "The name of a page in the file. It does not show the address."
  def page(address),
    do: :crypto.hash(:sha256, address) |> Base.encode16(case: :lower) |> String.slice(0, 16)

  @doc "Read one page. A status from 200 to 299 is good. An error or a redirect is not."
  def read(address) do
    started = System.monotonic_time(:millisecond)

    request =
      Koba.Outside.new(
        url: address,
        retry: false,
        redirect: false,
        decode_body: false,
        receive_timeout: @timeout,
        connect_options: [timeout: @timeout]
      )

    case Req.get(request) do
      {:ok, %{status: status}} ->
        %{
          ok: status in 200..299,
          status: status,
          millis: System.monotonic_time(:millisecond) - started
        }

      _ ->
        %{ok: false, status: nil, millis: nil}
    end
  rescue
    _ -> %{ok: false, status: nil, millis: nil}
  end

  @doc """
  Read the pages when a read is due, save the reads, and give one entry for each project with a page.
  An error never stops the sample of the delivery facts: the entry then says "not known".
  An empty list says that no project names a health page. Nil says that Koba could not find that out.
  """
  def sample(%{config: config, workspace: workspace} = args, now) do
    targets = args.health.() |> Enum.filter(&target?/1) |> Enum.take(@max_pages)

    if args.health_due and targets != [] do
      Store.health_record(config, workspace, reads(targets, args.reader), now)
    end

    rows =
      case targets != [] && Store.health_summary(config, workspace) do
        {:ok, rows} -> rows
        _ -> []
      end

    targets
    |> Enum.group_by(& &1.repository)
    |> Enum.sort()
    |> Enum.map(fn {repository, pages} -> entry(repository, pages, rows) end)
  rescue
    _ -> nil
  catch
    :exit, _ -> nil
  end

  defp target?(%{repository: repository, address: address, page: page}),
    do: is_binary(repository) and repository != "" and is_binary(address) and is_binary(page)

  defp target?(_other), do: false

  defp reads(targets, reader) do
    Koba.Work.Programs
    |> Task.Supervisor.async_stream_nolink(targets, &reader.(&1.address),
      max_concurrency: 4,
      timeout: @timeout * 3,
      on_timeout: :kill_task
    )
    |> Enum.zip(targets)
    |> Enum.map(fn {result, target} ->
      read =
        case result do
          {:ok, %{ok: ok} = read} when is_boolean(ok) -> read
          _ -> %{ok: false}
        end

      %{
        repository: target.repository,
        page: target.page,
        ok: read.ok,
        status: whole(read[:status], 100..599),
        millis: whole(read[:millis], 0..600_000)
      }
    end)
  end

  defp whole(number, range) when is_integer(number), do: if(number in range, do: number)
  defp whole(_other, _range), do: nil

  # Only the pages that the project names now are in the entry. `healthy` is nil when a page has no read.
  defp entry(repository, pages, rows) do
    names = MapSet.new(pages, & &1.page)
    known = Enum.filter(rows, &(&1.repository == repository and &1.page in names))
    complete? = length(known) == MapSet.size(names)

    %{
      repository: repository,
      pages: MapSet.size(names),
      sample: known |> Enum.map(& &1.sample) |> Enum.sum(),
      good: known |> Enum.map(& &1.good) |> Enum.sum(),
      first_at: known |> Enum.map(& &1.first_at) |> Enum.min(DateTime, fn -> nil end),
      last_at: known |> Enum.map(& &1.last_at) |> Enum.max(DateTime, fn -> nil end),
      healthy: if(complete?, do: Enum.all?(known, & &1.last_ok))
    }
  end
end
