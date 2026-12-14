defmodule Kura.Library.Verification do
  @formats %{epub: "application/epub+zip", pdf: "application/pdf", mp3: "audio/mpeg"}
  @max_bytes 128 * 1024 * 1024

  def mime_type(format), do: Map.fetch!(@formats, format)
  def max_bytes, do: @max_bytes

  def inspect_object(%{size_bytes: size}) when size > @max_bytes, do: {:error, :unavailable}

  def inspect_object(file) do
    if @formats[file.scope.format] == file.mime_type do
      dir = Path.join(System.tmp_dir!(), "kura-" <> Ecto.UUID.generate())
      File.mkdir!(dir)

      try do
        File.chmod!(dir, 0o700)
        path = Path.join(dir, "object")

        with :ok <- Kura.Storage.R2.fetch(file.object_key, path, file.size_bytes),
             :ok <- validate(path, file.scope.format) do
          hash =
            File.stream!(path, 64 * 1024)
            |> Enum.reduce(:crypto.hash_init(:sha256), fn bytes, ctx ->
              :crypto.hash_update(ctx, bytes)
            end)

          {:ok, Base.encode16(:crypto.hash_final(hash), case: :lower)}
        end
      after
        File.rm_rf!(dir)
      end
    else
      {:error, :invalid}
    end
  end

  defp validate(path, format) do
    script = Application.app_dir(:kura, "priv/validate_publication.py")

    case System.cmd("python3", ["-I", script, Atom.to_string(format), path],
           env: Enum.map(System.get_env(), fn {name, _} -> {name, nil} end),
           stderr_to_stdout: true
         ) do
      {_, 0} -> :ok
      {_, 65} -> {:error, :invalid}
      _ -> {:error, :unavailable}
    end
  end
end
