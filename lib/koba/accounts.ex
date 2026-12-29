defmodule Koba.Accounts do
  @moduledoc """
  The accounts of a server: the owner, and guests who can only read. A person signs in with a passkey, with
  GitHub, with an invite, or with a recovery code. See #57.

  The database has no secret: a passkey is a public key, and an invite and a recovery code are hashes. On one
  computer, Koba has no sign-in, and the person at the computer is the owner.
  """

  import Ecto.Query, only: [from: 2]

  alias Koba.Accounts.{Account, Github, Invite, Limit, Passkey, Person}
  alias Koba.{Notices, Repo, ServerMode, SignIn}

  # An invite works for this number of days.
  @invite_days 7
  # One request of a GitHub account in this number of days.
  @request_days 30
  # An open request goes away after this number of days.
  @open_days 90
  # The limits of the requests: of one network address in a day, of all new ones in a day, and of the open ones.
  @address_requests 3
  @day_requests 20
  @open_requests 50

  @topic "accounts"

  def subscribe, do: Phoenix.PubSub.subscribe(Koba.PubSub, @topic)
  defp broadcast, do: Phoenix.PubSub.broadcast(Koba.PubSub, @topic, :accounts_changed)

  def request_days, do: @request_days

  ## The accounts

  def list,
    do: Repo.all(from a in Account, order_by: [desc: a.role, asc: a.id], preload: :passkeys)

  def get(id) when is_integer(id), do: Repo.get(Account, id)
  def get(_id), do: nil

  @doc """
  The account of a session. A session without an account is from the sign-in service of the owner, so it
  gets the first owner.
  """
  def of(nil), do: nil
  def of(%{account_id: nil}), do: owner()
  def of(%{account_id: id}), do: get(id)

  @doc "The role of a session: `:owner` or `:guest`. On one computer, the person is the owner."
  def role(session) do
    cond do
      not ServerMode.on?() -> :owner
      session == nil -> :guest
      session.account_id == nil -> :owner
      account = get(session.account_id) -> String.to_existing_atom(account.role)
      true -> :guest
    end
  end

  @doc "The first owner. The sign-in service of the server makes this account at the first sign-in."
  def owner do
    Repo.one(from a in Account, where: a.role == "owner", order_by: a.id, limit: 1) ||
      create("owner", "Owner")
  end

  def create(role, name, fields \\ %{}) when role in ["owner", "guest"] do
    %Account{
      role: role,
      name: name(name),
      handle: :crypto.strong_rand_bytes(16),
      inserted_at: now()
    }
    |> struct!(fields)
    |> Repo.insert!()
    |> tap(fn _ -> broadcast() end)
  end

  @doc "Removes an account and ends its sessions. The last owner stays."
  def remove(id) do
    account = get(id)
    owners = Repo.aggregate(from(a in Account, where: a.role == "owner"), :count)

    cond do
      account == nil ->
        :ok

      account.role == "owner" and owners <= 1 ->
        {:error, "Koba needs one owner"}

      true ->
        SignIn.close_account(account.id)
        Repo.delete!(account)
        broadcast()
        :ok
    end
  end

  @doc "Sets the repositories that a guest sees."
  def set_projects(id, repositories) when is_list(repositories) do
    names = repositories |> Enum.filter(&is_binary/1) |> Enum.uniq() |> Enum.sort()
    Repo.update_all(from(a in Account, where: a.id == ^id), set: [projects: names])
    broadcast()
    :ok
  end

  @doc "If the account can see this repository. The owner sees each one."
  def sees?(%Account{role: "owner"}, _repository), do: true

  def sees?(%Account{projects: projects}, repository),
    do: String.downcase(repository) in Enum.map(projects, &String.downcase/1)

  def sees?(_account, _repository), do: false

  ## The passkeys

  def passkeys(account_id),
    do: Repo.all(from p in Passkey, where: p.account_id == ^account_id, order_by: p.id)

  def passkey(credential_id) when is_binary(credential_id),
    do: Repo.one(from p in Passkey, where: p.credential_id == ^credential_id, preload: :account)

  def passkey(_credential_id), do: nil

  @doc "Adds a passkey. Another account cannot have the same one."
  def add_passkey(account_id, credential_id, key, count, name) do
    row = %{
      account_id: account_id,
      credential_id: credential_id,
      key: key,
      sign_count: count,
      name: name(name),
      inserted_at: now()
    }

    case Repo.insert_all(Passkey, [row], on_conflict: :nothing) do
      {1, _} ->
        broadcast()
        :ok

      {0, _} ->
        {:error, "An account has this passkey already"}
    end
  end

  def used_passkey(passkey, count) do
    Repo.update_all(from(p in Passkey, where: p.id == ^passkey.id),
      set: [sign_count: count, used_at: now()]
    )

    :ok
  end

  @doc "Removes a passkey of this account."
  def remove_passkey(account_id, id) do
    Repo.delete_all(from p in Passkey, where: p.id == ^id and p.account_id == ^account_id)
    broadcast()
    :ok
  end

  ## The recovery code

  @doc "Makes a new recovery code, and gives it one time. The old one does not work after that."
  def new_recovery(account_id) do
    code = code()

    Repo.update_all(from(a in Account, where: a.id == ^account_id),
      set: [recovery_hash: hash(code)]
    )

    broadcast()
    code
  end

  @doc "The account of a recovery code. The code works one time."
  def recover(code) when is_binary(code) do
    hash = hash(String.trim(code))

    case Repo.update_all(
           from(a in Account, where: a.recovery_hash == ^hash, select: a),
           set: [recovery_hash: nil]
         ) do
      {1, [account]} -> {:ok, account}
      _ -> :error
    end
  end

  def recover(_code), do: :error

  ## The invites

  @doc "Makes an invite, and gives its code one time."
  def invite(role \\ "guest") when role in ["owner", "guest"] do
    code = code()
    now = now()

    Repo.insert!(%Invite{
      code_hash: hash(code),
      role: role,
      ends_at: DateTime.add(now, @invite_days, :day),
      inserted_at: now
    })

    broadcast()
    code
  end

  @doc "The invites that nobody used, and that still work."
  def invites do
    now = now()
    Repo.delete_all(from i in Invite, where: i.ends_at <= ^now and is_nil(i.used_at))
    Repo.all(from i in Invite, where: is_nil(i.used_at), order_by: [desc: i.id])
  end

  def revoke_invite(id) do
    Repo.delete_all(from i in Invite, where: i.id == ^id and is_nil(i.used_at))
    broadcast()
    :ok
  end

  @doc "Makes the account of an invite. Two requests with one code make one account."
  def accept(code, name) when is_binary(code) do
    now = now()
    hash = hash(String.trim(code))

    Repo.transaction(fn ->
      open =
        from i in Invite, where: i.code_hash == ^hash and is_nil(i.used_at) and i.ends_at > ^now

      case Repo.update_all(from(i in open, select: i), set: [used_at: now]) do
        {1, [invite]} ->
          account = create(invite.role, name)

          Repo.update_all(from(i in Invite, where: i.id == ^invite.id),
            set: [account_id: account.id]
          )

          account

        _ ->
          Repo.rollback(:no_invite)
      end
    end)
    |> case do
      {:ok, account} -> {:ok, account}
      _ -> :error
    end
  end

  def accept(_code, _name), do: :error

  ## The list of GitHub accounts

  @doc "The list of the owner: the invited accounts, the requests, and the blocked accounts."
  def people do
    clean(now())
    Repo.all(from p in Person, order_by: [asc: p.state, desc: p.asked_at, asc: p.id])
  end

  def open_requests, do: Repo.aggregate(from(p in Person, where: p.state == "asked"), :count)

  @doc """
  Adds a GitHub name to the list. Koba asks GitHub for the numeric ID of this name, and keeps the ID. An
  account that takes the same name later has another ID, and gets no access.
  """
  def invite_person(login) do
    with {:ok, %{id: id, login: login}} <- Github.lookup(login) do
      put_person(id, login, "invited")
      {:ok, login}
    end
  end

  @doc "The answer of the owner to a request: `:yes`, `:no`, or `:block`."
  def answer(id, answer) when answer in [:yes, :no, :block] do
    person = Repo.get(Person, id)
    now = now()

    fields =
      case answer do
        :yes -> [state: "invited", answered_at: now]
        # After a no, Koba keeps only the ID and the date.
        :no -> [state: "refused", answered_at: now, login: nil]
        :block -> [state: "blocked", answered_at: now]
      end

    if person do
      Repo.update_all(from(p in Person, where: p.id == ^id), set: fields)
      if answer != :yes, do: remove_github(person.github_id)
      broadcast()
    end

    :ok
  end

  @doc "Removes an account from the list, with the guest account that it gave."
  def remove_person(id) do
    if person = Repo.get(Person, id) do
      Repo.delete!(person)
      remove_github(person.github_id)
      broadcast()
    end

    :ok
  end

  defp remove_github(github_id) do
    guests = from a in Account, where: a.github_id == ^github_id and a.role == "guest"
    for account <- Repo.all(guests), do: remove(account.id)
  end

  defp put_person(id, login, state) do
    now = now()
    row = %{github_id: id, login: login, state: state, answered_at: now, inserted_at: now}

    Repo.insert_all(Person, [row],
      on_conflict: {:replace, [:login, :state, :answered_at]},
      conflict_target: :github_id
    )

    broadcast()
  end

  @doc """
  The account of a person that GitHub named. Gives `{:ok, account}`, or `:not_invited` when the ID is not on
  a list. Koba then stores nothing.
  """
  def github(id, login) when is_integer(id) do
    person = Repo.one(from p in Person, where: p.github_id == ^id)

    cond do
      account = Repo.one(from a in Account, where: a.github_id == ^id) ->
        Repo.update_all(from(a in Account, where: a.id == ^account.id),
          set: [github_login: login]
        )

        {:ok, account}

      id in Github.owners() ->
        {:ok, create("owner", login, %{github_id: id, github_login: login})}

      person != nil and person.state == "invited" ->
        {:ok, create("guest", login, %{github_id: id, github_login: login})}

      true ->
        :not_invited
    end
  end

  def github(_id, _login), do: :not_invited

  ## The requests for access

  @doc """
  What the page shows to a GitHub account without access: `:none` when it can ask, or `{:wait, date}` with the
  date of the next possible request. The page says nothing else, also after a no.
  """
  def request(github_id) do
    case Repo.one(from p in Person, where: p.github_id == ^github_id) do
      %{state: "blocked"} -> :closed
      %{asked_at: %DateTime{} = at} -> wait(at)
      _ -> :none
    end
  end

  defp wait(at) do
    next = DateTime.add(at, @request_days, :day)
    if DateTime.compare(next, now()) == :gt, do: {:wait, DateTime.to_date(next)}, else: :none
  end

  @doc """
  Keeps one request of a GitHub account. Gives `:asked` for a new one, `{:wait, date}` when the account asked
  in the last 30 days, `:closed` for a blocked account, and `:later` above a limit. Only `:asked` changes the
  database, and only `:asked` tells the owner.
  """
  def ask(github_id, login, address) when is_integer(github_id) do
    now = now()
    clean(now)

    case request(github_id) do
      :none ->
        cond do
          not Limit.take({:request, address}, @address_requests, 86_400) -> :later
          over?(now) -> :later
          true -> save_request(github_id, login, now)
        end

      other ->
        other
    end
  end

  defp over?(now) do
    day = DateTime.add(now, -1, :day)
    asked = from p in Person, where: not is_nil(p.asked_at)

    Repo.aggregate(from(p in asked, where: p.asked_at > ^day), :count) >= @day_requests or
      open_requests() >= @open_requests
  end

  # The database decides between two requests at the same moment: one of them changes the row.
  defp save_request(github_id, login, now) do
    old = DateTime.add(now, -@request_days, :day)
    row = %{github_id: github_id, login: login, state: "asked", asked_at: now, inserted_at: now}

    again =
      from p in Person,
        where: p.state in ["asked", "refused"] and (is_nil(p.asked_at) or p.asked_at <= ^old),
        update: [set: [state: "asked", login: ^login, asked_at: ^now, answered_at: nil]]

    case Repo.insert_all(Person, [row], on_conflict: again, conflict_target: :github_id) do
      {1, _} ->
        tell_owner()
        broadcast()
        :asked

      _ ->
        request(github_id)
    end
  end

  # One notification for all open requests. Koba sends no email.
  defp tell_owner, do: Notices.access(open_requests())

  @doc "Removes the open requests of 90 days, and the refused ones after their 30 days."
  def clean(now) do
    open = DateTime.add(now, -@open_days, :day)
    refused = DateTime.add(now, -@request_days, :day)

    Repo.delete_all(
      from p in Person,
        where:
          (p.state == "asked" and p.asked_at <= ^open) or
            (p.state == "refused" and p.asked_at <= ^refused)
    )

    :ok
  end

  ## Small parts

  defp code, do: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)
  defp hash(text), do: :sha256 |> :crypto.hash(text) |> Base.encode16(case: :lower)
  defp now, do: DateTime.utc_now(:second)

  defp name(text) do
    text = text |> to_string() |> String.replace(~r/[[:cntrl:]]/u, " ") |> String.trim()
    if text == "", do: "Person", else: String.slice(text, 0, 60)
  end
end
