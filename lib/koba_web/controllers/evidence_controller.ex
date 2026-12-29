defmodule KobaWeb.EvidenceController do
  use KobaWeb, :controller
  alias Koba.Work.Media

  def show(conn, _params) do
    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("cross-origin-resource-policy", "same-origin")
      |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
      |> put_resp_header("x-content-type-options", "nosniff")

    %{
      "owner" => owner,
      "name" => name,
      "number" => number,
      "run" => run,
      "attempt" => attempt,
      "index" => index
    } = conn.path_params

    if KobaWeb.TranscriptAccess.allowed?(get_session(conn, :origin)) and
         get_req_header(conn, "sec-fetch-site") in [[], ["same-origin"], ["none"]] do
      case Media.read(owner <> "/" <> name, number, run, attempt, index) do
        {:ok, mime, bytes} ->
          conn
          |> put_resp_header("accept-ranges", "bytes")
          |> put_resp_content_type(mime, nil)
          |> serve(bytes, get_req_header(conn, "range"))

        :error ->
          send_resp(conn, 404, "")
      end
    else
      send_resp(conn, 403, "")
    end
  end

  defp serve(conn, bytes, []), do: send_resp(conn, 200, bytes)

  defp serve(conn, bytes, request) do
    size = byte_size(bytes)

    with [range] when byte_size(range) <= 64 <- request,
         [_, first, last] <- Regex.run(~r/\Abytes=(\d*)-(\d*)\z/, range),
         {start, stop} when start <= stop and start < size <- limits(first, last, size) do
      conn
      |> put_resp_header("content-range", "bytes #{start}-#{stop}/#{size}")
      |> send_resp(206, binary_part(bytes, start, stop - start + 1))
    else
      _ -> conn |> put_resp_header("content-range", "bytes */#{size}") |> send_resp(416, "")
    end
  end

  defp limits("", "", _), do: :invalid
  defp limits("", last, size), do: {max(0, size - String.to_integer(last)), size - 1}
  defp limits(first, "", size), do: {String.to_integer(first), size - 1}

  defp limits(first, last, size),
    do: {String.to_integer(first), min(String.to_integer(last), size - 1)}
end
