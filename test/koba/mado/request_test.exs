defmodule Koba.Mado.RequestTest do
  @moduledoc "What Koba proposes for the words of the owner, without a model. See `docs/specs/k102-mado-a2ui.md`."
  use ExUnit.Case, async: true

  alias Koba.Mado.Request

  defp ticket(repository, number, agent \\ nil),
    do: %{repository: repository, number: number, title: "Synthetic #{number}", agent: agent}

  defp question(id, repository, number, names, only_page \\ false) do
    %{
      id: id,
      repository: repository,
      number: number,
      only_page: only_page,
      answers: Enum.map(names, &%{name: &1})
    }
  end

  defp world do
    %{
      repositories: ["example/repo", "example/shop", "other/shop"],
      tickets: [
        ticket("example/repo", 12),
        ticket("example/repo", 7, "working"),
        ticket("example/shop", 3),
        ticket("other/shop", 3),
        ticket("example/shop", "APP-7")
      ],
      questions: [question(41, "example/repo", 7, ["JSON", "CSV"])]
    }
  end

  defp read(words, context \\ %{}), do: Request.read(words, world(), context)
  defp proposal(action, fields), do: {:proposal, %{"action" => action, "fields" => fields}}
  defp repo(number), do: %{"repository" => "example/repo", "number" => number}

  test "K102-AC5 the rules read a ticket and what to do with it, in English and in Spanish" do
    for {words, action, fields} <- [
          {"start #12 in repo", "start", repo("12")},
          {"Work on ticket 12 of example/repo", "start", repo("12")},
          {"empieza el #12 de repo", "start", repo("12")},
          {"Inicia el ticket 12", "start", repo("12")},
          {"stop #7", "stop", repo("7")},
          {"detén el 7 de repo, ticket 7", "stop", repo("7")},
          {"pause #7 please", "pause", repo("7")},
          {"pausa el #7", "pause", repo("7")},
          {"continue #7", "continue", repo("7")},
          {"continúa el ticket 7", "continue", repo("7")},
          {"reanuda #7", "continue", repo("7")},
          {"add #12 to the queue", "queue_add", repo("12")},
          {"agrega el #12 a la cola", "queue_add", repo("12")},
          {"encola APP-7", "queue_add", %{"repository" => "example/shop", "number" => "APP-7"}},
          {"pause everything", "pause_all", %{}},
          {"pausa todo", "pause_all", %{}},
          {"continúa todo", "continue_all", %{}},
          {"pause the queue", "queue_pause", %{}},
          {"inicia la cola", "queue_start", %{}}
        ] do
      assert read(words) == proposal(action, fields), words
    end
  end

  test "K102-AC5 a ticket verb without a number takes the run that works" do
    assert read("stop the run of repo") == proposal("stop", repo("7"))
    assert read("stop") == proposal("stop", repo("7"))
    assert {:ask, "Which ticket?" <> _} = read("pause the work in shop")
  end

  test "K102-AC5 the status and one ticket only read" do
    assert read("status") == {:read, :status}
    assert read("¿cómo va?") == {:read, :status}
    assert read("show #12") == {:read, {:ticket, "example/repo", "12"}}
    assert read("muestra el ticket 12 de repo") == {:read, {:ticket, "example/repo", "12"}}
  end

  test "K102-AC6 two tickets give candidates, and no project gives one short question" do
    assert {:candidates, _text, [first, second]} = read("start #3")

    assert first == %{
             "action" => "start",
             "fields" => %{"repository" => "example/shop", "number" => "3"}
           }

    assert second["fields"]["repository"] == "other/shop"

    assert read("start #3 in other/shop") ==
             proposal("start", %{"repository" => "other/shop", "number" => "3"})

    assert {:ask, "Which project has the ticket 99?" <> _} = read("start #99")
    assert read("start #99 in repo") == proposal("start", repo("99"))
  end

  test "K102-AC7 new work without a ticket is a plan for the repository of the words" do
    words = "For repo, add a dark mode"

    assert read(words) ==
             proposal("plan_start", %{"repository" => "example/repo", "text" => words})

    words = "en example/shop quiero un modo oscuro"

    assert read(words) ==
             proposal("plan_start", %{"repository" => "example/shop", "text" => words})

    assert {:candidates, _text, [_, _]} = read("for shop, add a dark mode")
    assert read("make everything better") == :unknown
  end

  test "K102-AC8 the name of an answer of an open question is an answer" do
    assert read("CSV") == proposal("answer", %{"question" => 41, "answer" => "CSV"})
    assert read("responde json") == proposal("answer", %{"question" => 41, "answer" => "JSON"})

    assert read("answer: use both formats") ==
             proposal("answer", %{"question" => 41, "answer" => "use both formats"})

    only_page = %{world() | questions: [question(41, "example/repo", 7, ["Yes", "No"], true)]}
    assert {:ask, "No question waits" <> _} = Request.read("answer Yes", only_page)
  end

  test "K102-AC9 words inside a conversation use its ticket" do
    context = %{repository: "example/repo", number: "12"}
    assert read("stop", context) == proposal("stop", repo("12"))

    assert read("use the blue color for the button", context) ==
             proposal("say", Map.put(repo("12"), "message", "use the blue color for the button"))
  end

  test "K102-AC10 the choice of a model must be a real action with its real fields" do
    assert Request.checked(%{"action" => "queue_pause", "fields" => %{}}) ==
             proposal("queue_pause", %{})

    assert Request.checked(%{"action" => "queue_cost", "fields" => %{"dollars" => 5}}) ==
             proposal("queue_cost", %{"dollars" => 5})

    for wrong <- [
          %{"action" => "format_disk", "fields" => %{}},
          %{"action" => "queue_cost", "fields" => %{}},
          %{"action" => "queue_cost", "fields" => %{"dollars" => 5, "shell" => "rm"}},
          %{"action" => "queue_cost", "fields" => %{"dollars" => %{"a" => 1}}},
          %{"action" => "queue_pause"},
          "queue_pause"
        ],
        do: assert(Request.checked(wrong) == :refused)
  end
end
