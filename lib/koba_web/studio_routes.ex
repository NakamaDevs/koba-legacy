defmodule KobaWeb.StudioRoutes do
  @moduledoc """
  The addresses of Jido Studio. A build for production does not have the package, so it gets no address.
  See `docs/specs/k45-see-what-jido-does.md`.
  """

  # The kind of the build decides, and not if the package is there. So a missing package stops the build.
  @build Application.compile_env!(:koba, :build)

  if @build == :prod do
    defmacro studio, do: nil
  else
    # Studio only reads, because nothing here gives it another right. Keep it so.
    defmacro studio do
      quote do
        require JidoStudio.Router

        JidoStudio.Router.jido_studio("/studio",
          jido: Koba.Jido,
          on_mount: [KobaWeb.SignedIn]
        )
      end
    end
  end
end
