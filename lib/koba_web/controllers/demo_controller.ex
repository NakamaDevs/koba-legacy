defmodule KobaWeb.DemoController do
  @moduledoc "Gives the file of a demo video to the page Releases (#41). Only a person who can read the transcripts gets it."
  use KobaWeb, :controller

  # A video of 60 seconds is much smaller than this.
  @max 64 * 1024 * 1024

  def show(conn, %{"id" => id}) do
    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("cross-origin-resource-policy", "same-origin")
      |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
      |> put_resp_header("x-content-type-options", "nosniff")

    with true <- KobaWeb.TranscriptAccess.allowed?(get_session(conn, :origin)),
         true <- get_req_header(conn, "sec-fetch-site") in [[], ["same-origin"], ["none"]],
         {id, ""} <- Integer.parse(id),
         %{} = video <- Koba.Demo.get(id),
         "" <> path <- Koba.Demo.path(video),
         {:ok, %{size: size}} when size <= @max <- File.stat(path),
         {:ok, bytes} <- File.read(path) do
      conn
      |> put_resp_header("accept-ranges", "bytes")
      |> put_resp_content_type("video/mp4", nil)
      |> serve(bytes, get_req_header(conn, "range"))
    else
      false -> send_resp(conn, 403, "")
      _ -> send_resp(conn, 404, "")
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
