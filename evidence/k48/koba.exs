# A real Koba in its own process, with a synthetic workspace. `real_restart_test.exs` starts it.
#
#   mix run --no-start evidence/k48/koba.exs ROOT PORT
[root, port] = System.argv()
bin = Path.join(root, "bin")

Application.put_env(:koba, :start_jido, true)
Application.put_env(:koba, :durable_steps, true)
Application.put_env(:koba, :workspace, Path.join(root, "workspace"))
Application.put_env(:koba, :config_file, Path.join(root, "koba.json"))
Application.put_env(:koba, :rex, Path.join(bin, "rex"))

Application.put_env(:koba, :work_environment, [
  {"HOME", Path.join(root, "home")},
  {"PATH", bin <> ":" <> System.get_env("PATH")}
])

repo = Application.fetch_env!(:koba, Koba.Repo)
Application.put_env(:koba, Koba.Repo, Keyword.put(repo, :pool, DBConnection.ConnectionPool))
endpoint = Application.fetch_env!(:koba, KobaWeb.Endpoint)
http = [ip: {127, 0, 0, 1}, port: String.to_integer(port)]
Application.put_env(:koba, KobaWeb.Endpoint, Keyword.merge(endpoint, http: http, server: true))

{:ok, _} = Application.ensure_all_started(:koba)
File.write!(Path.join(root, "started"), System.pid())

# The click of the owner on the page.
click = fn click ->
  with {:ok, text} <- File.read(Path.join(root, "answer")) do
    [id, answer] = String.split(text, "\n")
    File.write!(Path.join(root, "answered"), inspect(Koba.Work.answer(id, answer)))
    File.rm!(Path.join(root, "answer"))
  end

  Process.sleep(100)
  click.(click)
end

click.(click)
