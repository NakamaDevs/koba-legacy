defmodule Koba.Repo.Migrations.CreateDemoVideos do
  use Ecto.Migration

  # One short demo video for one release of a repository, in one size (#41). The file of the video is in
  # the folder `.koba/demo` of the home folder. A row without a file says why the release has no video.
  def change do
    create table(:demo_videos) do
      add :repository, :string, null: false
      add :version, :string, null: false
      add :size, :string, null: false, default: "1:1"
      # waits, scenes, pictures, video, ready, none, or failed
      add :state, :string, null: false, default: "waits"
      add :reason, :text
      add :scenes, {:array, :map}, null: false, default: []
      add :checks, {:array, :map}, null: false, default: []
      add :file, :string
      add :seconds, :float
      add :width, :integer
      add :height, :integer
      add :cost, :float, null: false, default: 0.0
      add :made_at, :utc_datetime
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:demo_videos, [:repository, :version, :size])
  end
end
