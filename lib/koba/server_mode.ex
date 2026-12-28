defmodule Koba.ServerMode do
  @moduledoc """
  Koba on a server, behind a proxy with HTTPS. Only `KOBA_SERVER=true` in a build for production turns this
  on. See decisions 1 to 5 of `docs/specs/k36-sign-in-to-the-server.md`.

  `Koba.Application` reads the settings before its first process. Without the server mode, `settings/0` is nil.
  """

  # `inspect` must not show the other values.
  @derive {Inspect, only: [:host]}
  defstruct [:host, :issuer, :subject, :client_id, :client_secret]

  @text "This server starts no agent and no program. Use Koba on your computer."
  @here ["127.0.0.1", "localhost", "::1"]
  @names %{
    host: "PHX_HOST",
    issuer: "KOBA_OPENID_ISSUER",
    subject: "KOBA_OPENID_SUBJECT",
    client_id: "KOBA_OPENID_CLIENT_ID",
    client_secret: "KOBA_OPENID_CLIENT_SECRET"
  }

  @doc """
  Reads the settings from the environment for this kind of build. Gives `{:ok, nil}` on one computer. An
  error names each setting that is missing or wrong, and never its value.
  """
  def read(environment, build) do
    case {environment["KOBA_SERVER"], build} do
      {"true", :prod} ->
        settings(environment)

      {value, :prod} when value in [nil, ""] ->
        {:error, "A build for production starts only with KOBA_SERVER=true. See README.md."}

      {value, _build} when value in [nil, ""] ->
        {:ok, nil}

      {"true", _build} ->
        {:error,
         "KOBA_SERVER=true needs a build for production, because this one shows its errors."}

      _ ->
        {:error, "The only value of KOBA_SERVER is true. Without a server, remove this setting."}
    end
  end

  defp settings(environment) do
    wrong =
      for({field, name} <- @names, not good?(field, environment[name] || ""), do: name) ++
        for name <- ~w(DATABASE_URL SECRET_KEY_BASE),
            not good?(name, environment[name] || ""),
            do: name

    if wrong == [] do
      fields = for {field, name} <- @names, do: {field, environment[name]}
      {:ok, struct!(__MODULE__, Keyword.update!(fields, :host, &String.downcase/1))}
    else
      {:error, "These settings are missing or wrong: #{Enum.join(Enum.sort(wrong), ", ")}."}
    end
  end

  defp good?(:host, value),
    do: value =~ ~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\z/i

  defp good?(:issuer, value), do: address?(value)
  # The longest `sub` of OpenID Connect.
  defp good?(:subject, value), do: text?(value) and byte_size(value) <= 255
  # Phoenix needs this length for its cookies.
  defp good?("SECRET_KEY_BASE", value), do: byte_size(value) >= 64
  defp good?("DATABASE_URL", value), do: text?(value) and database?(value)
  defp good?(_field, value), do: text?(value)

  # The error of Ecto shows the full address with its password, so Ecto reads the address here first. A `#`, a
  # `?`, or a `/` of a password must be encoded. If not, a part of the password can look like the host.
  defp database?(value) do
    with {:ok, %URI{host: "" <> host, fragment: nil} = uri} when host != "" <- URI.new(value),
         true <- uri.userinfo != nil or not String.contains?(value, "@") do
      Ecto.Repo.Supervisor.parse_url(value)[:database] != nil
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp text?(value),
    do: value != "" and String.printable?(value) and String.trim(value) == value

  @doc "If Koba can ask this address: `https://`, or `http://` only on the same computer."
  def address?(value) when is_binary(value) do
    with {:ok, %URI{host: "" <> host, userinfo: nil, query: nil, fragment: nil} = uri}
         when host != "" <- URI.new(value) do
      uri.scheme == "https" or (uri.scheme == "http" and host in @here)
    else
      _ -> false
    end
  end

  def address?(_value), do: false

  @doc "The settings of the server, or nil on one computer."
  def settings, do: Application.get_env(:koba, :server_mode)

  def on?, do: settings() != nil

  @doc "The only name in the `Host` header that the server answers."
  def host, do: settings().host

  @doc "The only `Origin` of its pages."
  def origin, do: "https://" <> host()

  @doc "Why the server does not do something."
  def text, do: @text
end
