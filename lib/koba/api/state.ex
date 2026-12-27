defmodule Koba.Api.State do
  @moduledoc "The actions of `Koba.Api`. It has no data of its own: `Koba.Api.Answer` makes each map."
  use Ash.Resource, domain: Koba.Api, extensions: [AshJsonApi.Resource]

  alias Koba.Api.Answer

  # Without this, Ash removes the spaces of a text, and makes nil from a blank one.
  @as_it_is [trim?: false, allow_empty?: true]

  resource do
    require_primary_key? false
  end

  json_api do
    type "state"
  end

  actions do
    action :status, :map do
      run fn _input, _context -> {:ok, Answer.status()} end
    end

    action :tickets, :map do
      argument :repository, :string, constraints: @as_it_is
      run fn input, _context -> {:ok, Answer.tickets(input.arguments[:repository])} end
    end

    action :ticket, :map do
      argument :owner, :string, allow_nil?: false, constraints: @as_it_is
      argument :name, :string, allow_nil?: false, constraints: @as_it_is
      argument :number, :string, allow_nil?: false, constraints: @as_it_is

      run fn %{arguments: ticket}, _context ->
        case Answer.ticket("#{ticket.owner}/#{ticket.name}", ticket.number) do
          {:ok, answer} -> {:ok, answer}
          {:error, :not_found} -> {:error, Ash.Error.Query.NotFound.exception([])}
          {:error, reason} -> raise "Koba could not read the ticket: #{inspect(reason)}"
        end
      end
    end

    action :questions, :map do
      run fn _input, _context -> {:ok, Answer.questions()} end
    end
  end
end
