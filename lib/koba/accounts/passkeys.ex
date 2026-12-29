defmodule Koba.Accounts.Passkeys do
  @moduledoc """
  The passkeys of the accounts. The library `wax_` does each check of WebAuthn, so Koba writes no
  cryptography. See #57.

  A passkey belongs to the name of the server, so it works only there, with HTTPS. A challenge is good for
  two minutes and for one answer.
  """

  alias Koba.Accounts
  alias Koba.Accounts.Account
  alias Koba.ServerMode

  @seconds 120

  @doc "If this Koba can use passkeys: only a server has a name with HTTPS."
  def on?, do: ServerMode.on?()

  @doc """
  The start for a new passkey of an account: the challenge to keep, and the options for the browser. The
  browser makes no second passkey on the same device.
  """
  def start_new(%Account{} = account) do
    challenge = Wax.new_registration_challenge(common() ++ [attestation: "none"])

    options = %{
      challenge: encode(challenge.bytes),
      rp: %{id: challenge.rp_id, name: "Koba"},
      user: %{id: encode(account.handle), name: account.name, displayName: account.name},
      pubKeyCredParams: [%{type: "public-key", alg: -7}, %{type: "public-key", alg: -257}],
      authenticatorSelection: %{residentKey: "required", userVerification: "required"},
      excludeCredentials:
        for(
          key <- Accounts.passkeys(account.id),
          do: %{type: "public-key", id: key.credential_id}
        ),
      attestation: "none",
      timeout: @seconds * 1000
    }

    {challenge, options}
  end

  @doc "Checks the answer of the browser, and adds the passkey to the account."
  def finish_new(%Account{} = account, challenge, %{} = answer, name) do
    with {:ok, object} <- decode(answer["attestationObject"]),
         {:ok, client} <- decode(answer["clientDataJSON"]),
         {:ok, {data, _attestation}} <- Wax.register(object, client, challenge),
         %{credential_id: id, credential_public_key: key} <- data.attested_credential_data do
      Accounts.add_passkey(
        account.id,
        encode(id),
        :erlang.term_to_binary(key),
        data.sign_count,
        name
      )
    else
      {:error, "" <> text} -> {:error, text}
      _ -> {:error, "The passkey did not work"}
    end
  rescue
    _ -> {:error, "The passkey did not work"}
  end

  def finish_new(_account, _challenge, _answer, _name), do: {:error, "The passkey did not work"}

  @doc """
  The start of a sign-in, or of a confirmation of this account. Without an account, the device shows the
  passkeys that it has for this server.
  """
  def start_use(account \\ nil) do
    challenge = Wax.new_authentication_challenge(common())

    allowed =
      if account,
        do:
          for(
            key <- Accounts.passkeys(account.id),
            do: %{type: "public-key", id: key.credential_id}
          ),
        else: []

    options = %{
      challenge: encode(challenge.bytes),
      rpId: challenge.rp_id,
      userVerification: "required",
      allowCredentials: allowed,
      timeout: @seconds * 1000
    }

    {challenge, options}
  end

  @doc "Checks the answer of the browser. Gives `{:ok, account}` for a passkey that Koba knows, or `:error`."
  def finish_use(challenge, %{} = answer) do
    with %{account: %Account{} = account} = passkey <- Accounts.passkey(answer["id"]),
         {:ok, id} <- decode(answer["id"]),
         {:ok, data} <- decode(answer["authenticatorData"]),
         {:ok, signature} <- decode(answer["signature"]),
         {:ok, client} <- decode(answer["clientDataJSON"]),
         key = :erlang.binary_to_term(passkey.key, [:safe]),
         {:ok, result} <- Wax.authenticate(id, data, signature, client, challenge, [{id, key}]),
         true <- fresh?(passkey, result.sign_count) do
      Accounts.used_passkey(passkey, result.sign_count)
      {:ok, account}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def finish_use(_challenge, _answer), do: :error

  # A count that does not go up can be a copy of the passkey. A passkey in a cloud always gives 0.
  defp fresh?(passkey, count), do: count == 0 or count > passkey.sign_count

  defp common do
    [
      origin: ServerMode.origin(),
      rp_id: ServerMode.host(),
      user_verification: "required",
      timeout: @seconds,
      trusted_attestation_types: [:none, :self, :basic, :uncertain, :attca, :anonca],
      verify_trust_root: false
    ]
  end

  def encode(bytes), do: Base.url_encode64(bytes, padding: false)

  defp decode("" <> text), do: Base.url_decode64(text, padding: false)
  defp decode(_other), do: :error
end
