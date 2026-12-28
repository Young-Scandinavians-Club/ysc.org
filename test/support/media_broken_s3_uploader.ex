defmodule Ysc.Media.BrokenTestS3Uploader do
  @moduledoc false

  def upload(_path, _key, _opts), do: raise("storage is unavailable")
end
