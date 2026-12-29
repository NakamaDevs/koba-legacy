defmodule Koba.Sandbox.Provider do
  @moduledoc "A provider receives one prepared trial. It owns its lifecycle and returns evidence."

  @callback run(map()) :: %{
              status: :passed | :failed | :limit,
              conditions: map(),
              measurements: map(),
              checks: list(),
              artifacts: list()
            }

  def measurements do
    %{
      cold_us: nil,
      first_us: nil,
      warm_us: nil,
      test_us: nil,
      idle_bytes: nil,
      observed_bytes: nil,
      peak_bytes: nil,
      cpu_us: nil,
      reductions: nil,
      disk_bytes: nil,
      sleep_us: nil,
      wake_us: nil,
      tokens: nil,
      cents: nil,
      isolation: nil,
      recovered_bytes: nil
    }
  end
end
