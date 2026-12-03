defmodule SoundboardWeb.SoundboardLiveTest do
  @moduledoc false
  use SoundboardWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Soundboard.{Accounts.User, Repo, Sound, Tag}
  import Mock

  setup %{conn: conn} do
    Repo.delete_all(Sound)
    Repo.delete_all(User)

    {:ok, user} =
      %User{}
      |> User.changeset(%{
        username: "testuser",
        discord_id: "123",
        avatar: "test.jpg"
      })
      |> Repo.insert()

    {:ok, sound} =
      %Sound{}
      |> Sound.changeset(%{
        filename: "test.mp3",
        source_type: "local",
        user_id: user.id
      })
      |> Repo.insert()

    conn = conn |> init_test_session(%{user_id: user.id})

    {:ok, conn: conn, user: user, sound: sound}
  end

  describe "Soundboard LiveView" do
    test "mounts successfully with user session", %{conn: conn} do
      {:ok, _, html} = live(conn, "/")

      assert html =~ "Soundboard"
      # Check for the main content instead of a specific container
      assert html =~ "SoundBored"
    end

    test "can search sounds", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      view
      |> element("form")
      |> render_change(%{"query" => "test"})

      rendered = render(view)
      assert rendered =~ "test.mp3"
    end

    test "sound pads have no random, favorite or uploader clutter", %{conn: conn} do
      {:ok, view, html} = live(conn, "/")
      refute has_element?(view, "[phx-click='play_random']")
      refute has_element?(view, "[phx-click='toggle_favorite']")
      refute has_element?(view, "#favorites-filter")
      refute html =~ "by testuser"
    end

    test "can play sound", %{conn: conn, sound: sound} do
      {:ok, view, _html} = live(conn, "/")

      with_mock Soundboard.AudioPlayer, play_sound: fn _, _ -> :ok end do
        rendered =
          view
          |> element("[phx-click='play'][phx-value-name='#{sound.filename}']")
          |> render_click()

        assert rendered =~ sound.filename
      end
    end

    test "a bottom bar FX chip plays sounds with that effect until it is tapped again", %{
      conn: conn,
      sound: sound
    } do
      {:ok, view, _html} = live(conn, "/")
      assert has_element?(view, ".studio-controls #fx-chips #fx-robot[aria-pressed='false']")

      view |> element("#fx-robot") |> render_click()
      assert has_element?(view, "#fx-robot[aria-pressed='true']")
      assert_push_event(view, "fx-changed", %{effect: "robot"})

      with_mock Soundboard.AudioPlayer, play_sound: fn _, _, _ -> :ok end do
        view
        |> element("[phx-click='play'][phx-value-name='#{sound.filename}']")
        |> render_click()

        assert_called(Soundboard.AudioPlayer.play_sound(:_, :_, "robot"))
      end

      view |> element("#fx-robot") |> render_click()
      assert has_element?(view, "#fx-robot[aria-pressed='false']")
      assert_push_event(view, "fx-changed", %{effect: nil})

      with_mock Soundboard.AudioPlayer, play_sound: fn _, _ -> :ok end do
        view
        |> element("[phx-click='play'][phx-value-name='#{sound.filename}']")
        |> render_click()

        assert_called(Soundboard.AudioPlayer.play_sound(:_, :_))
      end
    end

    test "the browser's saved FX is restored on every page and bad values are ignored", %{
      conn: conn
    } do
      {:ok, view, _} = conn |> put_connect_params(%{"fx" => "demon"}) |> live("/")
      assert has_element?(view, "#fx-demon[aria-pressed='true']")

      {:ok, view, _} = conn |> put_connect_params(%{"fx" => "demon"}) |> live("/moments")
      assert has_element?(view, "#fx-demon[aria-pressed='true']")

      {:ok, view, _} = conn |> put_connect_params(%{"fx" => "rm -rf"}) |> live("/")
      refute has_element?(view, ".fx-chip[aria-pressed='true']")
    end

    test "several tags can be selected and narrow the grid together", %{conn: conn, user: user} do
      funny = %Tag{} |> Tag.changeset(%{name: "funny"}) |> Repo.insert!()
      sam = %Tag{} |> Tag.changeset(%{name: "sam"}) |> Repo.insert!()

      for {name, tags} <- [{"both.mp3", [funny, sam]}, {"only-funny.mp3", [funny]}] do
        %Sound{}
        |> Sound.changeset(%{filename: name, source_type: "local", user_id: user.id, tags: tags})
        |> Repo.insert!()
      end

      {:ok, view, _html} = live(conn, "/")
      chip = fn tag -> element(view, "#tag-filters button[phx-value-tag='#{tag}']") end

      render_click(chip.("funny"))
      html = render_click(chip.("sam"))
      assert html =~ "both"
      refute html =~ "only-funny"
      assert has_element?(view, "button[phx-value-tag='sam'][aria-pressed='true']")
      assert has_element?(view, "#tag-match-toggle", "Match all")

      html = view |> element("#tag-match-toggle") |> render_click()
      assert html =~ "Match any"
      assert html =~ "both"
      assert html =~ "only-funny"

      view |> element("#tag-match-toggle") |> render_click()
      html = render_click(chip.("sam"))
      assert html =~ "only-funny"
      refute has_element?(view, "#tag-match-toggle")

      view |> element("#clear-tag-filters") |> render_click()
      refute has_element?(view, "button[aria-pressed='true']")
    end

    test "can open and close upload modal", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      # First verify we can see the Add sound button
      assert render(view) =~ "Add sound"

      # Click the Add Sound button and verify modal appears
      view
      |> element("[phx-click='show_upload_modal']")
      |> render_click()

      # The modal should be visible now, verify its presence using form ID and content
      assert has_element?(view, "#upload-form")
      assert has_element?(view, "form[phx-submit='save_upload']")
      assert has_element?(view, "select[name='source_type']")
      assert render(view) =~ "Source Type"

      # Close the modal using the correct phx-click value
      view
      |> element("[phx-click='close_upload_modal']")
      |> render_click()

      # Verify modal is gone by checking for the form
      refute has_element?(view, "#upload-form")
    end

    test "edit modal trims the silence at the start of a local sound", %{conn: conn, sound: sound} do
      File.mkdir_p!(uploads_dir())
      path = Path.join(uploads_dir(), sound.filename)
      on_exit(fn -> File.rm(path) end)

      assert {_, 0} =
               System.cmd(System.find_executable("ffmpeg"), [
                 "-v",
                 "error",
                 "-y",
                 "-f",
                 "lavfi",
                 "-i",
                 "sine=duration=1,adelay=700:all=1",
                 path
               ])

      {:ok, view, _html} = live(conn, "/")
      view |> element("[phx-click='edit'][phx-value-id='#{sound.id}']") |> render_click()

      assert view |> element("#trim-silence-button") |> render_click() =~
               "Trimmed 0.69 s of silence"

      assert view |> element("#trim-silence-button") |> render_click() =~
               "No silence at the start to trim"
    end

    test "can edit sound", %{conn: conn, sound: sound} do
      {:ok, view, _html} = live(conn, "/")

      rendered =
        view
        |> element("[phx-click='edit'][phx-value-id='#{sound.id}']")
        |> render_click()

      assert rendered =~ "Edit Sound"

      params = %{
        "filename" => "updated",
        "source_type" => "local",
        "volume" => "80"
      }

      uploads_dir = uploads_dir()
      File.mkdir_p!(uploads_dir)

      test_file = Path.join(uploads_dir, "test.mp3")
      updated_file = Path.join(uploads_dir, "updated.mp3")

      unless File.exists?(test_file) do
        File.write!(test_file, "test content")
      end

      # Target the edit form specifically
      view
      |> element("#edit-form")
      |> render_submit(params)

      # Clean up both original and updated files
      File.rm_rf!(test_file)
      File.rm_rf!(updated_file)

      updated_sound = Repo.get(Sound, sound.id)
      assert updated_sound.filename == "updated.mp3"
      assert_in_delta updated_sound.volume, 0.8, 0.0001
    end

    test "shared sounds can be edited by any signed-in user but only deleted by the uploader", %{
      conn: conn
    } do
      {:ok, other_user} =
        %User{}
        |> User.changeset(%{
          username: "other_#{System.unique_integer([:positive])}",
          discord_id: Integer.to_string(System.unique_integer([:positive])),
          avatar: "other.jpg"
        })
        |> Repo.insert()

      {:ok, other_sound} =
        %Sound{}
        |> Sound.changeset(%{
          filename: "other-owned.mp3",
          source_type: "local",
          user_id: other_user.id
        })
        |> Repo.insert()

      {:ok, view, _html} = live(conn, "/")

      assert has_element?(view, "[phx-click='edit'][phx-value-id='#{other_sound.id}']")

      rendered =
        view
        |> element("[phx-click='edit'][phx-value-id='#{other_sound.id}']")
        |> render_click()

      assert rendered =~ "Edit Sound"
      refute rendered =~ "Delete Sound"
    end

    test "edit validation preserves the current sound extension when checking duplicates", %{
      conn: conn,
      user: user
    } do
      {:ok, current_sound} =
        %Sound{}
        |> Sound.changeset(%{
          filename: "current.wav",
          source_type: "local",
          user_id: user.id
        })
        |> Repo.insert()

      {:ok, _existing_sound} =
        %Sound{}
        |> Sound.changeset(%{
          filename: "taken.wav",
          source_type: "local",
          user_id: user.id
        })
        |> Repo.insert()

      {:ok, view, _html} = live(conn, "/")

      view
      |> element("[phx-click='edit'][phx-value-id='#{current_sound.id}']")
      |> render_click()

      view
      |> element("#edit-form")
      |> render_change(%{
        "_target" => ["filename"],
        "sound_id" => current_sound.id,
        "filename" => "taken"
      })

      assert render(view) =~ "A sound with that name already exists"
    end

    test "slider volume change persists on save", %{conn: conn, sound: sound} do
      {:ok, view, _html} = live(conn, "/")

      view
      |> element("[phx-click='edit'][phx-value-id='#{sound.id}']")
      |> render_click()

      render_hook(view, :update_volume, %{"volume" => 27, "target" => "edit"})

      base_filename = Path.rootname(sound.filename)

      view
      |> element("#edit-form")
      |> render_submit(%{
        "filename" => base_filename,
        "source_type" => sound.source_type,
        "volume" => "27"
      })

      updated_sound = Repo.get!(Sound, sound.id)
      assert_in_delta updated_sound.volume, 0.27, 0.0001
    end

    test "can delete sound", %{conn: conn, sound: sound} do
      {:ok, view, _html} = live(conn, "/")

      uploads_dir = uploads_dir()
      test_file = Path.join(uploads_dir, "test.mp3")
      File.mkdir_p!(uploads_dir)
      File.write!(test_file, "test content")

      view
      |> element("[phx-click='edit'][phx-value-id='#{sound.id}']")
      |> render_click()

      view
      |> element("[phx-click='show_delete_confirm']")
      |> render_click()

      view
      |> element("[phx-click='delete_sound']")
      |> render_click()

      File.rm_rf!(test_file)

      assert Repo.get(Sound, sound.id) == nil
    end

    test "url upload allows setting url before name", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      view
      |> element("[phx-click='show_upload_modal']")
      |> render_click()

      view
      |> element("select[name='source_type']")
      |> render_change(%{"source_type" => "url"})

      html =
        view
        |> element("#upload-form")
        |> render_change(%{"url" => "https://example.com/beep.mp3"})

      refute html =~ "Please select a file"
      refute html =~ "can't be blank"
      assert html =~ "https://example.com/beep.mp3"
    end

    test "can upload sound from url", %{conn: conn, user: user} do
      {:ok, view, _html} = live(conn, "/")

      view
      |> element("[phx-click='show_upload_modal']")
      |> render_click()

      view
      |> element("select[name='source_type']")
      |> render_change(%{"source_type" => "url"})

      params = %{
        "url" => "https://example.com/wow.mp3",
        "name" => "wow"
      }

      view
      |> element("#upload-form")
      |> render_submit(params)

      new_sound = Repo.get_by!(Sound, filename: "wow.mp3")
      assert new_sound.source_type == "url"
      assert new_sound.url == "https://example.com/wow.mp3"
      assert new_sound.user_id == user.id

      Repo.delete!(new_sound)
    end

    test "upload sound from url saves provided volume", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      view
      |> element("[phx-click='show_upload_modal']")
      |> render_click()

      view
      |> element("select[name='source_type']")
      |> render_change(%{"source_type" => "url"})

      view
      |> element("#upload-form")
      |> render_submit(%{
        "url" => "https://example.com/soft.mp3",
        "name" => "soft",
        "volume" => "25"
      })

      sound = Repo.get_by!(Sound, filename: "soft.mp3")
      assert_in_delta sound.volume, 0.25, 0.0001

      Repo.delete!(sound)
    end

    test "deleting a local sound removes the file", %{conn: conn, sound: sound} do
      {:ok, view, _html} = live(conn, "/")

      uploads_dir = uploads_dir()
      File.mkdir_p!(uploads_dir)
      sound_path = Path.join(uploads_dir, sound.filename)
      File.write!(sound_path, "test content")

      view
      |> element("[phx-click='edit'][phx-value-id='#{sound.id}']")
      |> render_click()

      view
      |> element("[phx-click='show_delete_confirm']")
      |> render_click()

      view
      |> element("[phx-click='delete_sound']")
      |> render_click()

      refute File.exists?(sound_path)
      assert Repo.get(Sound, sound.id) == nil
    end

    test "failed rename keeps original file", %{conn: conn, user: user, sound: sound} do
      {:ok, conflict_sound} =
        %Sound{}
        |> Sound.changeset(%{
          filename: "conflict.mp3",
          source_type: "local",
          user_id: user.id
        })
        |> Repo.insert()

      uploads_dir = uploads_dir()
      File.mkdir_p!(uploads_dir)

      original_path = Path.join(uploads_dir, sound.filename)
      conflict_path = Path.join(uploads_dir, conflict_sound.filename)

      File.write!(original_path, "original")
      File.rm_rf!(conflict_path)

      on_exit(fn ->
        uploads_dir = uploads_dir()
        File.rm_rf!(Path.join(uploads_dir, sound.filename))
        File.rm_rf!(Path.join(uploads_dir, "conflict.mp3"))
      end)

      {:ok, view, _html} = live(conn, "/")

      view
      |> element("[phx-click='edit'][phx-value-id='#{sound.id}']")
      |> render_click()

      _html =
        view
        |> element("#edit-form")
        |> render_submit(%{
          "filename" => "conflict",
          "source_type" => "local",
          "url" => "",
          "sound_id" => Integer.to_string(sound.id)
        })

      assert File.exists?(original_path)
      refute File.exists?(conflict_path)
      assert Repo.get!(Sound, sound.id).filename == sound.filename
    end

    test "handles pubsub updates", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/")

      Soundboard.PubSubTopics.broadcast_files_updated()

      # Just verify the view is still alive
      assert render(view) =~ "SoundBored"
    end
  end

  describe "bulk tag" do
    test "adds a tag to every selected sound and keeps existing tags", %{
      conn: conn,
      user: user,
      sound: sound
    } do
      old = %Tag{} |> Tag.changeset(%{name: "old"}) |> Repo.insert!()

      other =
        %Sound{}
        |> Sound.changeset(%{
          filename: "other.mp3",
          source_type: "local",
          user_id: user.id,
          tags: [old]
        })
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, "/")
      view |> element("#toggle-selecting") |> render_click()
      render_click(view, "toggle_select", %{"id" => to_string(sound.id)})
      render_click(view, "toggle_select", %{"id" => to_string(other.id)})

      html = view |> form("#tag-selected", tag: " Talking ") |> render_submit()
      assert html =~ "Tagged 2 sounds"

      names = fn id ->
        Sound |> Repo.get!(id) |> Repo.preload(:tags) |> Map.get(:tags) |> Enum.map(& &1.name)
      end

      assert names.(sound.id) == ["talking"]
      assert Enum.sort(names.(other.id)) == ["old", "talking"]
    end
  end

  describe "bulk delete" do
    setup %{user: user} do
      {:ok, other_user} =
        %User{}
        |> User.changeset(%{
          username: "other_#{System.unique_integer([:positive])}",
          discord_id: Integer.to_string(System.unique_integer([:positive])),
          avatar: "other.jpg"
        })
        |> Repo.insert()

      second =
        %Sound{}
        |> Sound.changeset(%{filename: "second.mp3", source_type: "local", user_id: user.id})
        |> Repo.insert!()

      foreign =
        %Sound{}
        |> Sound.changeset(%{
          filename: "foreign.mp3",
          source_type: "local",
          user_id: other_user.id
        })
        |> Repo.insert!()

      {:ok, second: second, foreign: foreign}
    end

    test "deletes multiple selected sounds and their files", %{
      conn: conn,
      sound: sound,
      second: second,
      foreign: foreign
    } do
      uploads_dir = uploads_dir()
      File.mkdir_p!(uploads_dir)
      paths = Enum.map([sound, second], &Path.join(uploads_dir, &1.filename))
      Enum.each(paths, &File.write!(&1, "test content"))

      {:ok, view, _html} = live(conn, "/")

      view |> element("#toggle-selecting") |> render_click()
      view |> element("#select-sound-#{sound.id}") |> render_click()
      view |> element("#select-sound-#{second.id}") |> render_click()

      assert render(view) =~ "2 selected"

      view |> element("#delete-selected") |> render_click()
      assert has_element?(view, "#bulk-delete-modal", "second")

      rendered = view |> element("#confirm-bulk-delete") |> render_click()

      assert rendered =~ "Deleted 2 sounds"
      assert Repo.get(Sound, sound.id) == nil
      assert Repo.get(Sound, second.id) == nil
      assert Repo.get(Sound, foreign.id)
      Enum.each(paths, &refute(File.exists?(&1)))
      refute has_element?(view, "#selection-toolbar")
    end

    test "sounds owned by other users can be selected but are not deleted", %{
      conn: conn,
      sound: sound,
      second: second,
      foreign: foreign
    } do
      {:ok, view, _html} = live(conn, "/")

      view |> element("#toggle-selecting") |> render_click()
      refute has_element?(view, "#select-sound-#{foreign.id}[disabled]")

      view |> element("#select-sound-#{foreign.id}") |> render_click()
      assert render(view) =~ "1 selected"
      assert has_element?(view, "#delete-selected[disabled]")

      view |> element("button", "Select all shown") |> render_click()
      assert render(view) =~ "3 selected"
      assert has_element?(view, "#delete-selected", "Delete 2")

      view |> element("#delete-selected") |> render_click()
      refute has_element?(view, "#bulk-delete-modal", "foreign")
      view |> element("#confirm-bulk-delete") |> render_click()

      assert Repo.get(Sound, foreign.id)
      refute Repo.get(Sound, sound.id)
      refute Repo.get(Sound, second.id)
    end

    test "cancelling keeps the selection and the sounds", %{conn: conn, sound: sound} do
      {:ok, view, _html} = live(conn, "/")

      view |> element("#toggle-selecting") |> render_click()
      view |> element("#select-sound-#{sound.id}") |> render_click()
      view |> element("#delete-selected") |> render_click()
      view |> element("[phx-click='hide_bulk_delete_confirm']") |> render_click()

      refute has_element?(view, "#bulk-delete-modal")
      assert render(view) =~ "1 selected"
      assert Repo.get(Sound, sound.id)
    end
  end

  describe "bulk download" do
    test "links the selected sounds to one download", %{conn: conn, sound: sound} do
      other =
        %Sound{}
        |> Sound.changeset(%{filename: "other.mp3", source_type: "local", user_id: sound.user_id})
        |> Repo.insert!()

      {:ok, view, _html} = live(conn, "/")
      view |> element("#toggle-selecting") |> render_click()
      assert has_element?(view, "button#download-selected[disabled]")

      view |> element("#select-sound-#{sound.id}") |> render_click()
      view |> element("#select-sound-#{other.id}") |> render_click()

      ids = Enum.join(Enum.sort([sound.id, other.id]), ",")

      assert has_element?(
               view,
               ~s{a#download-selected[href="/sounds/download?ids=#{URI.encode_www_form(ids)}"]}
             )
    end
  end

  defp uploads_dir do
    Soundboard.UploadsPath.dir()
  end
end
