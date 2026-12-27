defmodule Koba.Api do
  @moduledoc """
  What a program can ask Koba: four actions that only read, and `start`, `stop`, and `answer`. Each one
  calls the same functions as the pages, and `KobaWeb.Api` checks the access before. See
  `docs/specs/k29-use-koba-from-outside.md` and `docs/specs/k31-act-from-outside.md`.

  The pinned versions of Ash have known advisories. So this domain has no data layer, no policy, no
  attribute, and no relationship, and a request cannot select, filter, or sort.
  """
  use Ash.Domain,
    otp_app: :koba,
    extensions: [AshJsonApi.Domain],
    validate_config_inclusion?: true

  json_api do
    # There is no actor here. The plug writes the errors, without the request.
    authorize? false
    log_errors? false

    # The other three actions have no route here: `AshJsonApi` needs one more package for POST. The plug
    # calls them itself.
    routes do
      base_route "/", Koba.Api.State do
        route :get, "/status", :status
        route :get, "/tickets", :tickets, query_params: [:repository]
        route :get, "/tickets/:owner/:name/:number", :ticket
        route :get, "/questions", :questions
      end
    end
  end

  resources do
    resource Koba.Api.State
  end
end
