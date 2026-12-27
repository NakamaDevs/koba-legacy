defmodule KobaWeb.ApiRouter do
  @moduledoc "The addresses of `Koba.Api`. Only `KobaWeb.Api` calls it, after its checks."
  use AshJsonApi.Router, domains: [Koba.Api], prefix: "/api"
end
