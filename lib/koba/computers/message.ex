defmodule Koba.Computers.Message do
  @moduledoc """
  The fixed list of the messages between the server and a computer, for both sides. A message with
  another name, another field, or a wrong value is refused as a whole. See decisions 18 to 20 and 26 of
  `docs/specs/k34-many-computers.md`.

  The reason never repeats a part of the message, and no function here makes an atom from it.
  """

  @reasons ~w(unknown_message wrong_message unknown_folder file_error read_failed)
  @clone ~w(folder repository branch changes last_commit_at worktrees worktrees_outside)
  @worktree ~w(folder branch changes last_commit_at)
  # The most clones of a computer, and the most worktrees of a clone.
  @most 2_000

  @doc "The most bytes of a message from the server."
  def longest_from_server, do: 16_000

  @doc "The most bytes of a message from a computer."
  def longest_from_computer, do: 1_000_000

  @doc "If one message can have all these clones, so that single ones cannot add up to more."
  def fits?(clones),
    do: length(clones) <= @most and byte_size(Jason.encode!(clones)) <= longest_from_computer()

  @doc "Checks a message on the computer. An error has the identifier only when it is a good one."
  def from_server("read", %{"id" => id} = fields) when map_size(fields) == 1,
    do: if(id?(id), do: {:ok, {:read, id}}, else: wrong(nil))

  def from_server("read_folder", %{"id" => id, "folder" => folder} = fields)
      when map_size(fields) == 2 do
    cond do
      not id?(id) -> wrong(nil)
      # The computer looks for this name in its own list, so an absolute path is only unknown there.
      not text?(folder, 1_000) -> wrong(id)
      true -> {:ok, {:read_folder, id, folder}}
    end
  end

  def from_server("replaced", fields) when fields == %{}, do: {:ok, :replaced}

  def from_server(name, fields) when name in ~w(read read_folder replaced),
    do: wrong(good_id(fields))

  def from_server(_name, fields), do: {:error, good_id(fields), "unknown_message"}

  @doc "Checks a message on the server."
  def from_computer("add", %{"key_hash" => hash} = fields) when map_size(fields) == 1 do
    if is_binary(hash) and hash =~ ~r/\A[0-9a-f]{64}\z/, do: {:ok, {:add, hash}}, else: wrong()
  end

  def from_computer("state", %{"id" => id, "clones" => clones} = fields)
      when map_size(fields) == 4 do
    version = fields["version"]
    rex = fields["rex"]

    if (id == nil or id?(id)) and is_binary(version) and version =~ ~r/\A[\w.+-]{1,40}\z/ and
         rex in ~w(works off not_installed) and items?(clones, &clone?/1),
       do: {:ok, {:state, id, %{version: version, rex: rex, clones: clones}}},
       else: wrong()
  end

  def from_computer("folder", %{"id" => id, "clone" => clone} = fields)
      when map_size(fields) == 2,
      do: if(id?(id) and clone?(clone), do: {:ok, {:folder, id, clone}}, else: wrong())

  def from_computer("refused", %{"id" => id, "reason" => reason} = fields)
      when map_size(fields) == 2 do
    if (id == nil or id?(id)) and reason in @reasons,
      do: {:ok, {:refused, id, reason}},
      else: wrong()
  end

  def from_computer(name, _fields) when name in ~w(add state folder refused), do: wrong()
  def from_computer(_name, _fields), do: {:error, "unknown_message"}

  @doc "If a computer can send this name of a clone or a worktree."
  def folder?(folder) do
    text?(folder, 1_000) and
      not Enum.any?(String.split(folder, "/"), &(&1 in ["", ".", ".."]))
  end

  defp clone?(%{} = clone) do
    fields?(clone, @clone) and work?(clone) and known?(clone["worktrees_outside"]) and
      repository?(clone["repository"]) and items?(clone["worktrees"], &worktree?/1)
  end

  defp clone?(_other), do: false

  defp worktree?(%{} = worktree), do: fields?(worktree, @worktree) and work?(worktree)
  defp worktree?(_other), do: false

  defp work?(item) do
    folder?(item["folder"]) and (item["branch"] == nil or text?(item["branch"], 500)) and
      known?(item["changes"]) and time?(item["last_commit_at"])
  end

  defp fields?(map, names),
    do: map_size(map) == length(names) and Enum.all?(names, &is_map_key(map, &1))

  # No folder can be in the list two times.
  defp items?(items, check) do
    is_list(items) and length(items) <= @most and Enum.all?(items, check) and
      items |> Enum.uniq_by(& &1["folder"]) |> length() == length(items)
  end

  defp repository?(nil), do: true

  defp repository?(name),
    do: is_binary(name) and name =~ ~r"\A[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}\z"

  # Nil says that Git gave no answer.
  defp known?(number),
    do: number == nil or (is_integer(number) and number in 0..10_000_000)

  # Nil says that Git gave no answer, and this text says that there is no commit.
  defp time?(time) when time in [nil, "none"], do: true

  defp time?(text),
    do: text?(text, 40) and match?({:ok, _time, _offset}, DateTime.from_iso8601(text))

  @doc "If this is one line of text that is not longer than this."
  def text?(text, longest) do
    is_binary(text) and String.printable?(text) and String.length(text) <= longest and
      not (text =~ ~r/[\x00-\x1f\x7f]/)
  end

  defp good_id(%{"id" => id}), do: if(id?(id), do: id)
  defp good_id(_fields), do: nil

  defp id?(id), do: is_binary(id) and id =~ ~r/\A[A-Za-z0-9_-]{1,64}\z/

  defp wrong, do: {:error, "wrong_message"}
  defp wrong(id), do: {:error, id, "wrong_message"}
end
