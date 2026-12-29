# Run without loading the application, its configuration or its dependencies.
Code.require_file("../lib/koba/stories.ex", __DIR__)
Code.require_file("../lib/koba/stories/cli.ex", __DIR__)

case Koba.Stories.CLI.run(System.argv()) do
  0 -> :ok
  status -> System.halt(status)
end
