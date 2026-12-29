# Run only with a dedicated test database and synthetic assets.
# The caller supplies two kernel files built from guest.c, one with KOBA_WRONG.
if Mix.env() != :test or
     not String.starts_with?(System.get_env("KOBA_TEST_DATABASE") || "", "koba_test_") do
  raise "Use a dedicated Koba test database."
end

root = System.fetch_env!("KOBA_SMOKE_ROOT")
runtime = System.fetch_env!("KOBA_QEMU_ROOT")
experiment = System.fetch_env!("KOBA_SMOKE_EXPERIMENT")

sha = fn path ->
  path
  |> File.stream!([], 65_536)
  |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
  |> :crypto.hash_final()
  |> Base.encode16(case: :lower)
end

asset = fn name ->
  path = Path.join(root, name)
  %{path: path, sha256: sha.(path)}
end

qemu = Path.join(runtime, "bin/qemu-system-aarch64")
img = Path.join(runtime, "bin/qemu-img")

config = fn kernel ->
  %{
    qemu: qemu,
    qemu_sha256: sha.(qemu),
    qemu_img: img,
    qemu_img_sha256: sha.(img),
    assets: %{kernel: asset.(kernel), initrd: asset.("initrd"), disk: asset.("base.raw")},
    memory_mib: 128,
    timeout_ms: 15_000
  }
end

for app <- [:logger, :ecto_sql, :postgrex, :jido] do
  {:ok, _} = Application.ensure_all_started(app)
end

Logger.configure(level: :warning)
{:ok, _} = Koba.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(Koba.Repo, :auto)
{:ok, jido} = Koba.Jido.start_link()

scope = %{workspace: "synthetic-local", experiment: experiment}
good = %{id: "control", candidate: "original", seed: 100}
bad = %{id: "candidate", candidate: "candidate", seed: 100}
{:ok, first} = Koba.Sandbox.Trials.run(scope, good, config.("good.bin"))
{:ok, second} = Koba.Sandbox.Trials.run(scope, bad, config.("bad.bin"))
"passed" = first["status"]
"failed" = second["status"]
5050 = first["actual"]
5051 = second["actual"]
"confirmed" = first["cleanup"]
"confirmed" = second["cleanup"]
false = first["scratch_id"] == second["scratch_id"]

:ok = GenServer.stop(jido)
{:ok, _} = Koba.Jido.start_link()
{:ok, ^first} = Koba.Sandbox.Trials.run(scope, good, config.("good.bin"))
{:ok, ^second} = Koba.Sandbox.Trials.run(scope, bad, config.("bad.bin"))
{:ok, [_, _]} = Koba.Sandbox.Trials.history(scope, good.id)
{:ok, [_, _]} = Koba.Sandbox.Trials.history(scope, bad.id)

for {name, result} <- [{"control", first}, {"candidate", second}] do
  IO.puts(
    "#{name}: #{result["status"]} #{result["actual"]}/#{result["expected"]}; cleanup #{result["cleanup"]}; #{result["scratch_id"]}"
  )
end

IO.puts("Jido restart and duplicate requests: saved results reused; two events per trial.")
