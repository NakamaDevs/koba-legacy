defmodule Koba.Accounts.Limit do
  @moduledoc """
  The limit for wrong tries and for requests of one network address. The counts are only in memory, with a
  hash of the address, so Koba stores nothing about a person who does not get access. See #57.
  """
  use GenServer

  @table __MODULE__

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set])
    Process.send_after(self(), :clean, :timer.minutes(10))
    {:ok, nil}
  end

  @impl true
  def handle_info(:clean, state) do
    now = System.system_time(:second)
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:<, :"$1", now}], [true]}])
    Process.send_after(self(), :clean, :timer.minutes(10))
    {:noreply, state}
  end

  @doc """
  Counts one use of `key`. Gives false when the key had `most` uses in the last `seconds`. Without the
  process, each use is permitted, so a fault of this part does not close the sign-in.
  """
  def take(key, most, seconds) do
    now = System.system_time(:second)
    id = :erlang.phash2(key, 4_294_967_296)

    case :ets.lookup(@table, id) do
      [{^id, count, ends}] when ends > now ->
        if count < most, do: :ets.update_counter(@table, id, {2, 1}) <= most, else: false

      _ ->
        :ets.insert(@table, {id, 1, now + seconds})
        true
    end
  rescue
    ArgumentError -> true
  end

  @doc "If the key is at its limit now, without a count."
  def full?(key, most) do
    now = System.system_time(:second)
    id = :erlang.phash2(key, 4_294_967_296)

    case :ets.lookup(@table, id) do
      [{^id, count, ends}] when ends > now -> count >= most
      _ -> false
    end
  rescue
    ArgumentError -> false
  end
end
