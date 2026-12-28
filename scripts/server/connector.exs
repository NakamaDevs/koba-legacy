# A real connector for the proof, with an invented clone in its own home folder. It uses the code of Koba, as
# `mix koba.connector`, and gets the certificate authority of the proxy.
#
#   connector.exs CODE
#
# Each second, it writes the number of its present connection to /tmp/connection, or "none".
[code] = System.argv()

home = "/tmp/home"
clone = Path.join(home, "work/invented-clone")
File.mkdir_p!(Path.join(home, ".koba"))
File.chmod!(Path.join(home, ".koba"), 0o700)
File.mkdir_p!(clone)

git = fn arguments ->
  {_text, 0} =
    System.cmd("git", ["-C", clone, "-c", "user.name=Invented", "-c", "user.email=a@example.test"] ++ arguments,
      stderr_to_stdout: true
    )
end

git.(~w(init --quiet --initial-branch=main))
git.(~w(commit --quiet --allow-empty --message=invented))

File.write!(
  Path.join(home, ".koba/connector.json"),
  Jason.encode!(%{
    server: "https://koba.example.test",
    folders: [%{name: "work", path: Path.join(home, "work")}]
  })
)

[{:Certificate, authority, :not_encrypted}] = :public_key.pem_decode(File.read!("/tmp/authority.crt"))
{:ok, _} = Application.ensure_all_started([:websockex, :jason, :logger])
# The state has the version of Koba, as with the command.
:ok = Application.load(:koba)

# There is no Rex here, so the state says so.
options = [home: home, cacerts: [authority], program: "/tmp/no-rex"]
:ok = Koba.Connector.add(code, options)
{:ok, connector} = Koba.Connector.start(options)
IO.puts("added")

show = fn show, last, number ->
  client = :sys.get_state(connector).client
  number = if client != nil and client != last, do: number + 1, else: number
  File.write!("/tmp/connection.new", if(client, do: "#{number}", else: "none"))
  File.rename!("/tmp/connection.new", "/tmp/connection")
  Process.sleep(1_000)
  show.(show, client || last, number)
end

show.(show, nil, 0)
