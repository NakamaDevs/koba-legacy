defmodule KobaWeb.DemoComponents do
  @moduledoc "The demo videos of the releases on the page Releases (#41). See `Koba.Demo`."
  use KobaWeb, :html

  alias Koba.Demo

  attr :videos, :list, required: true
  attr :releases, :list, required: true
  attr :allowed?, :boolean, default: false

  def demo_videos(assigns) do
    ~H"""
    <.card id="demo-videos">
      <.card_header>
        <.card_title class="text-lg">Demo videos</.card_title>
        <.card_description>
          A short video for a release that a user can notice: the problem, the new way, the result. Koba makes
          it on this computer from pages with example data. You publish it. Koba posts it nowhere.
        </.card_description>
      </.card_header>
      <.card_content class="space-y-4 text-sm">
        <form
          :if={@allowed? && @releases != []}
          id="demo-make-form"
          phx-submit="demo-make"
          class="flex flex-wrap items-end gap-3"
        >
          <label class="space-y-1">
            <span class="block font-medium">Release</span>
            <select
              id="demo-release"
              name="release"
              required
              class="h-9 max-w-full rounded-md border border-input bg-background px-2 text-sm"
            >
              <option
                :for={release <- @releases}
                value={"#{release.repository} #{release.tag}"}
              >
                {release.repository} {release.tag}
              </option>
            </select>
          </label>
          <label class="space-y-1">
            <span class="block font-medium">Size</span>
            <select
              id="demo-size"
              name="size"
              class="h-9 rounded-md border border-input bg-background px-2 text-sm"
            >
              <option :for={size <- Demo.sizes()} value={size} selected={size == "1:1"}>
                {size}
              </option>
            </select>
          </label>
          <.button
            type="submit"
            id="demo-make"
            variant="outline"
            size="sm"
            data-confirm="A small session of Claude writes the scenes. It costs money. Make the video?"
          >
            <.lucide name="lucide-clapperboard" class="mr-1.5 size-3.5" /> Make the video
          </.button>
        </form>
        <p :if={@releases == []} id="demo-no-release" class="text-muted-foreground">
          Koba knows no release with a tag yet, so it can make no video.
        </p>
        <p :if={@videos == [] && @releases != []} id="demo-none" class="text-muted-foreground">
          No release has a video yet. A repository needs the file <code>.koba/demo.json</code>
          with the pages that have example data.
        </p>

        <ul :if={@videos != []} class="divide-y border-y">
          <li :for={video <- @videos} id={"demo-video-#{video.id}"} class="space-y-2 py-3">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="min-w-0 font-medium [overflow-wrap:anywhere]">
                {video.repository} {video.version}
                <span class="font-normal text-muted-foreground">· {video.size}</span>
              </div>
              <div class="flex items-center gap-2">
                <.badge variant={badge_kind(video.state)} data-demo-state={video.state}>
                  {state_text(video.state)}
                </.badge>
                <.button
                  :if={@allowed? && !Demo.working?(video)}
                  id={"demo-remove-#{video.id}"}
                  variant="ghost"
                  size="sm"
                  phx-click="demo-remove"
                  phx-value-id={video.id}
                  data-confirm="Remove this video and its file?"
                >
                  Remove
                </.button>
              </div>
            </div>
            <p :if={video.reason} data-demo-reason class="[overflow-wrap:anywhere]">
              {video.reason}
            </p>
            <video
              :if={Demo.path(video)}
              id={"demo-player-#{video.id}"}
              controls
              muted
              playsinline
              preload="metadata"
              src={~p"/releases/demo/#{video.id}"}
              class="max-h-[28rem] w-full max-w-md rounded-md border bg-black"
            ></video>
            <p :if={Demo.path(video)} class="text-xs text-muted-foreground">
              {video.seconds} seconds · {video.width} x {video.height} points · no sound ·
              <.link
                href={~p"/releases/demo/#{video.id}"}
                download={"demo-#{video.version}.mp4"}
                class="underline underline-offset-4"
              >
                Get the file
              </.link>
            </p>
            <ol :if={video.scenes != []} class="list-decimal space-y-0.5 pl-5 text-xs">
              <li :for={scene <- video.scenes} class="[overflow-wrap:anywhere]">
                <span class="text-muted-foreground">{scene_kind(scene["kind"])}:</span>
                {scene["text"]}
                <span :if={scene["page"]} class="text-muted-foreground">· page {scene["page"]}</span>
                <span :if={scene["seconds"]} class="text-muted-foreground">
                  · {scene["seconds"]} s
                </span>
              </li>
            </ol>
            <ul :if={video.checks != []} class="space-y-0.5 text-xs">
              <li
                :for={check <- video.checks}
                class={[
                  "flex items-start gap-1.5",
                  !check["ok"] && "text-rose-700 dark:text-rose-300"
                ]}
              >
                <.lucide
                  name={if check["ok"], do: "lucide-circle-check", else: "lucide-circle-x"}
                  class="mt-0.5 size-3.5 shrink-0"
                />
                <span class="[overflow-wrap:anywhere]">{check["text"]}</span>
              </li>
            </ul>
          </li>
        </ul>
      </.card_content>
    </.card>
    """
  end

  defp state_text("waits"), do: "Waits"
  defp state_text("scenes"), do: "Writes the scenes"
  defp state_text("pictures"), do: "Takes the pictures"
  defp state_text("video"), do: "Makes the video"
  defp state_text("ready"), do: "Ready"
  defp state_text("none"), do: "No video"
  defp state_text("failed"), do: "Failed"
  defp state_text(other), do: other

  defp badge_kind("ready"), do: "default"
  defp badge_kind("failed"), do: "destructive"
  defp badge_kind(_state), do: "secondary"

  defp scene_kind("problem"), do: "The problem"
  defp scene_kind("new"), do: "The new way"
  defp scene_kind("result"), do: "The result"
  defp scene_kind("name"), do: "The name"
  defp scene_kind(other), do: other
end
