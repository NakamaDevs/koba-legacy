defmodule Koba.Delivery.Targets.Receipt do
  @moduledoc "Check the source, stage and evidence of one typed receipt."

  alias Koba.Delivery.Targets.Policy
  alias Koba.Work.Artifacts

  @fields ~w(id repository number revision destination attempt stage version digest proof)
  @proof ~w(checks changelog demo signature running_digest visible_test installation reason)
  @stages ~w(submitted in_review approved available accepted rejected failed rollback)

  def validate(receipt, policy) do
    cond do
      not Policy.keys?(receipt, @fields) ->
        {:error, :invalid_receipt}

      not Policy.key?(receipt["id"]) or not Policy.key?(receipt["destination"]) ->
        {:error, :invalid_receipt}

      receipt["attempt"] not in 1..1_000 or receipt["stage"] not in @stages ->
        {:error, :invalid_receipt}

      Map.take(receipt, ~w(repository number revision version)) !=
          Map.take(policy, ~w(repository number revision version)) ->
        {:error, :receipt_mismatch}

      not digest?(receipt) or not proof?(receipt["proof"], receipt["stage"]) ->
        {:error, :invalid_receipt}

      true ->
        :ok
    end
  end

  defp digest?(receipt) do
    Policy.digest?(receipt["digest"]) or
      (receipt["stage"] == "failed" and is_nil(receipt["digest"]))
  end

  defp proof?(proof, stage) do
    Policy.keys?(proof, @proof) and
      (stage not in ~w(failed rejected rollback) or Policy.text?(proof["reason"])) and
      Enum.all?(proof, fn
        {"checks", checks} ->
          is_map(checks) and map_size(checks) <= 32 and
            Enum.all?(checks, fn {name, result} -> Policy.text?(name) and outcome?(result) end)

        {name, ref} when name in ~w(changelog demo) ->
          Artifacts.safe?(ref)

        {name, digest} when name in ~w(signature running_digest) ->
          Policy.digest?(digest)

        {"visible_test", test} ->
          Policy.keys?(test, ~w(name outcome)) and Policy.text?(test["name"]) and
            outcome?(test["outcome"])

        {"installation", install} ->
          Policy.keys?(install, ~w(clean digest version environment outcome)) and
            is_boolean(install["clean"]) and Policy.digest?(install["digest"]) and
            Policy.key?(install["version"]) and Policy.text?(install["environment"]) and
            outcome?(install["outcome"])

        {"reason", text} ->
          Policy.text?(text)
      end)
  end

  defp outcome?(value), do: value in ~w(passed failed)

  def missing(policy, destination) do
    proof = destination["proof"]
    checks = Enum.all?(policy["checks"], fn name -> proof["checks"][name] == "passed" end)

    base = [
      {"checks", checks},
      {"changelog", is_binary(proof["changelog"])},
      {"demo", is_binary(proof["demo"])},
      {"signature", not destination["signature"] or Policy.digest?(proof["signature"])},
      {"digest", Policy.digest?(destination["digest"])},
      {"version", destination["version"] == policy["version"]}
    ]

    acceptance =
      if destination["kind"] == "server" do
        [
          {"running_digest",
           proof["running_digest"] == destination["digest"] and
             Policy.digest?(destination["digest"])},
          {"visible_test", proof["visible_test"]["outcome"] == "passed"}
        ]
      else
        install = proof["installation"]

        valid =
          install["clean"] == true and install["digest"] == destination["digest"] and
            install["version"] == policy["version"] and install["outcome"] == "passed"

        [{"installation", valid}]
      end

    for {key, present?} <- base ++ acceptance, not present?, do: key
  end
end
