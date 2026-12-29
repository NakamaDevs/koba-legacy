defmodule Koba.DurableTimerFixture do
  @moduledoc "A synthetic Flow that waits for a time. See `Koba.DurableFixture`."
  use Jido.Flow, name: "koba_durable_timer_fixture"

  flow do
    timer("wake", after_ms: 60_000)
    output(result("wake"))
  end
end
