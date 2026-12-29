defmodule Koba.Simulator.Inbox do
  @moduledoc """
  The simulated sources of the inbox (#143): a channel of Slack, a mailbox with JMAP, and a project of a
  monitoring service. Their messages are in `inbox` of the seed, and no request changes them.

  It also has the simulated thread of Discord for #104: `GET` gives the messages of Koba and the ones that a
  person wrote, and `POST` writes one as a person. Without `author` in its body, the person is the owner of
  the seed. So a pilot can answer a question of Koba as the owner, and try it as another account.
  """

  alias Koba.Simulator.World

  def answer("slack", "GET", ["conversations.history"], _body, query) do
    case seed()["slack"][to_string(query["channel"])] do
      nil -> {200, %{"ok" => false, "error" => "channel_not_found"}}
      messages -> {200, %{"ok" => true, "messages" => messages, "has_more" => false}}
    end
  end

  # One request has the two calls of JMAP, so one answer has the list of the mails.
  def answer("mail", "POST", [], %{"methodCalls" => calls}, _query) when is_list(calls) do
    mails = seed()["mail"] || []

    {200,
     %{
       "methodResponses" => [
         ["Email/query", %{"ids" => Enum.map(mails, & &1["id"])}, "a"],
         ["Email/get", %{"list" => mails}, "b"]
       ]
     }}
  end

  def answer("monitoring", "GET", ["api", "0", "projects", organization, project, "issues"], _, _) do
    case seed()["monitoring"]["#{organization}/#{project}"] do
      nil -> {404, %{"detail" => "The requested resource does not exist"}}
      issues -> {200, issues}
    end
  end

  def answer("discord", "GET", ["channels", thread, "messages"], _body, _query) do
    World.get(fn state ->
      sent =
        for message <- state["messages"], message["thread"] == thread do
          %{
            "id" => message["id"],
            "content" => message["content"],
            "author" => %{"id" => "koba", "bot" => true},
            "timestamp" => message["at"]
          }
        end

      written =
        for reply <- state["replies"] || [], reply["thread"] == thread, do: reply["message"]

      # Discord gives the newest first.
      {200, Enum.reverse(Enum.reverse(sent) ++ Enum.reverse(written))}
    end)
  end

  def answer("discord", "POST", ["channels", thread, "messages"], body, _query) do
    answer =
      World.get_and_update(fn state ->
        author = to_string(body["author"] || state["discord"]["owner"] || "0")
        asked = Enum.find(state["messages"], &(&1["id"] == body["reply_to"]))

        message =
          %{
            "id" => "reply-#{state["next"]}",
            "content" => to_string(body["content"]),
            "author" => %{"id" => author},
            "timestamp" => World.now()
          }
          |> Map.merge(
            if(asked,
              do: %{"referenced_message" => Map.take(asked, ["id", "content"])},
              else: %{}
            )
          )

        state =
          state
          |> Map.update!("next", &(&1 + 1))
          |> Map.update("replies", [%{"thread" => thread, "message" => message}], fn replies ->
            [%{"thread" => thread, "message" => message} | replies]
          end)
          |> World.record("Discord", "A person wrote", "thread #{thread}", %{
            "text" => message["content"],
            "account" => author
          })

        {{200, message}, state}
      end)

    World.tell()
    answer
  end

  def answer(service, method, path, _body, _query) do
    World.unknown(service, "#{method} /#{Enum.join(path, "/")}")

    {501,
     %{
       "message" => "The simulator of #{service} does not know #{method} /#{Enum.join(path, "/")}"
     }}
  end

  defp seed do
    Map.merge(%{"slack" => %{}, "mail" => [], "monitoring" => %{}}, World.seed()["inbox"] || %{})
  end
end
