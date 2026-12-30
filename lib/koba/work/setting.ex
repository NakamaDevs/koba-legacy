defmodule Koba.Work.Setting do
  @moduledoc "The default place of an agent, the folder of the repositories on each server, and the models."
  use Ecto.Schema

  schema "work_settings" do
    field :place, :string, default: "headless"
    field :server, :string
    field :folders, :map, default: %{}
    # The places for the heavy steps, and the load above which they wait. See `Koba.Work.Heavy`.
    field :heavy_steps, :integer
    field :load_limit, :integer

    # The model of each step, and if a later review reads only what changed. See `Koba.Work.Models`.
    field :models, :map, default: %{}
    field :short_reviews, :boolean, default: false

    # The queue of tickets: "off", "on", or "stopped" after three failures, since when, and the highest cost
    # of a day. See `Koba.Work.Queue`.
    field :queue, :string, default: "off"
    field :queue_since, :utc_datetime_usec
    field :day_cost, :float

    # If a step can use a paid API key of the shell, and if a paid profile can take the place of one with a
    # limit. Only the owner turns these on. See `Koba.Work.Subscriptions`.
    field :paid_keys, :boolean, default: false
    field :paid_fallback, :boolean, default: false

    # For each kind of step ("claude", "fix", "review"): `%{"first" => id, "second" => id or "wait"}`.
    field :choices, :map, default: %{}

    # The state of the queue before "Pause all", so that "Continue all" starts it only when it was on.
    field :queue_before, :string

    # The place of the check programs of a ticket: "host" or "machine". Then the free memory and the free
    # disk in MiB that stay when Koba makes a machine, and the minutes without work after which a machine
    # sleeps. See `Koba.Sandbox.TicketMachine` and `Koba.Sandbox.Machines`.
    field :checks_place, :string, default: "host"
    field :machine_memory_reserve, :integer, default: 4096
    field :machine_disk_reserve, :integer, default: 10_240
    field :machine_idle, :integer, default: 10
  end
end
