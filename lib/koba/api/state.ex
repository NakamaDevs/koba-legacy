defmodule Koba.Api.State do
  @moduledoc "The actions of `Koba.Api`. It has no data of its own: `Koba.Api.Answer` makes each map."
  use Ash.Resource, domain: Koba.Api, extensions: [AshJsonApi.Resource]

  alias Koba.Api.{Act, Answer, Pages}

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
      # `KobaWeb.Api` calls the action itself then, so the caller gets the reason of an error.
      argument :now, :boolean, default: false, public?: false

      run fn
        %{arguments: %{now: true} = ticket}, _context ->
          done(Answer.read_ticket("#{ticket.owner}/#{ticket.name}", ticket.number))

        %{arguments: ticket}, _context ->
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

    # `Koba.Api.Pages.check/1` looked at the fields of the address before.
    action :page, :map do
      argument :fields, :map, allow_nil?: false
      run fn input, _context -> done(Pages.read(input.arguments.fields)) end
    end

    # `Koba.Api.Act.check/2` looked at the fields of the body before Ash gets them.
    action :start, :map do
      argument :repository, :string, allow_nil?: false, constraints: @as_it_is
      argument :number, :string, allow_nil?: false, constraints: @as_it_is
      argument :fields, :map, allow_nil?: false

      run fn %{arguments: ticket}, _context ->
        done(Act.start(ticket.repository, ticket.number, ticket.fields))
      end
    end

    action :stop, :map do
      argument :repository, :string, allow_nil?: false, constraints: @as_it_is
      argument :number, :string, allow_nil?: false, constraints: @as_it_is

      run fn %{arguments: ticket}, _context ->
        done(Act.stop(ticket.repository, ticket.number))
      end
    end

    action :answer, :map do
      argument :id, :string, allow_nil?: false, constraints: @as_it_is
      argument :answer, :string, allow_nil?: false, constraints: @as_it_is

      run fn %{arguments: question}, _context ->
        done(Act.answer(question.id, question.answer))
      end
    end
  end

  # `KobaWeb.Api` gives this error its status. Another error is an exception.
  defp done({:ok, answer}), do: {:ok, answer}
  defp done({:error, code, text}), do: {:ok, %{error: %{code: code, text: text}}}
end
