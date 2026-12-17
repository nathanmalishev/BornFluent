defmodule LanguageApp.Storage.SigV4Test do
  use ExUnit.Case, async: true

  alias LanguageApp.Storage.SigV4

  @access_key_id "AKIAIOSFODNN7EXAMPLE"
  @secret_access_key "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
  @aws_now ~U[2013-05-24 00:00:00Z]

  defp aws_opts(extra \\ []) do
    Keyword.merge(
      [
        access_key_id: @access_key_id,
        secret_access_key: @secret_access_key,
        region: "us-east-1",
        service: "s3",
        now: @aws_now,
        expires_in: 86_400
      ],
      extra
    )
  end

  describe "presign_url/3" do
    test "matches the AWS SigV4 query-parameter test vector" do
      url =
        SigV4.presign_url(
          "GET",
          "https://examplebucket.s3.amazonaws.com/test.txt",
          aws_opts()
        )

      uri = URI.parse(url)

      assert uri.scheme == "https"
      assert uri.host == "examplebucket.s3.amazonaws.com"
      assert uri.path == "/test.txt"

      params = URI.decode_query(uri.query)

      assert params["X-Amz-Algorithm"] == "AWS4-HMAC-SHA256"

      assert params["X-Amz-Credential"] ==
               "AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request"

      assert params["X-Amz-Date"] == "20130524T000000Z"
      assert params["X-Amz-Expires"] == "86400"
      assert params["X-Amz-SignedHeaders"] == "host"

      assert params["X-Amz-Signature"] ==
               "aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"
    end

    test "is deterministic for fixed time and credentials" do
      url = "https://acct.r2.cloudflarestorage.com/bucket/covers/hello.jpg"

      opts = [
        access_key_id: "key",
        secret_access_key: "secret",
        region: "auto",
        service: "s3",
        now: ~U[2026-01-01 00:00:00Z],
        expires_in: 3600
      ]

      first = SigV4.presign_url("GET", url, opts)
      second = SigV4.presign_url("GET", url, opts)
      assert first == second
    end

    test "includes signed content-type in SignedHeaders for presigned PUT" do
      url = "https://acct.r2.cloudflarestorage.com/bucket/audio/clip.mp3"

      presigned =
        SigV4.presign_url(
          "PUT",
          url,
          access_key_id: "key",
          secret_access_key: "secret",
          region: "auto",
          service: "s3",
          now: ~U[2026-01-01 00:00:00Z],
          expires_in: 900,
          headers: [{"content-type", "audio/mpeg"}]
        )

      params = presigned |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      assert params["X-Amz-SignedHeaders"] == "content-type;host"
      assert params["X-Amz-Expires"] == "900"
      assert params["X-Amz-Signature"] =~ ~r/^[0-9a-f]{64}$/
    end

    test "percent-encodes unicode and spaces in object keys" do
      url =
        SigV4.presign_url(
          "GET",
          "https://acct.r2.cloudflarestorage.com/bucket/audio/你好 世界.mp3",
          access_key_id: "key",
          secret_access_key: "secret",
          region: "auto",
          service: "s3",
          now: ~U[2026-01-01 00:00:00Z],
          expires_in: 60
        )

      uri = URI.parse(url)
      assert uri.path == "/bucket/audio/%E4%BD%A0%E5%A5%BD%20%E4%B8%96%E7%95%8C.mp3"
    end
  end

  describe "sign_headers/5" do
    test "matches the AWS SigV4 Authorization header test vector" do
      headers =
        SigV4.sign_headers(
          "GET",
          "https://examplebucket.s3.amazonaws.com/test.txt",
          [{"range", "bytes=0-9"}],
          "",
          aws_opts()
        )

      header_map = Map.new(headers)

      assert header_map["x-amz-date"] == "20130524T000000Z"

      assert header_map["x-amz-content-sha256"] ==
               "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

      assert header_map["authorization"] ==
               "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, " <>
                 "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, " <>
                 "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"
    end

    test "signs the payload hash for PUT requests" do
      headers =
        SigV4.sign_headers(
          "PUT",
          "https://acct.r2.cloudflarestorage.com/bucket/file.txt",
          [{"content-type", "text/plain"}],
          "hello",
          access_key_id: "key",
          secret_access_key: "secret",
          region: "auto",
          service: "s3",
          now: ~U[2026-01-01 00:00:00Z]
        )

      header_map = Map.new(headers)

      assert header_map["x-amz-content-sha256"] ==
               "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"

      assert header_map["authorization"] =~
               ~r/^AWS4-HMAC-SHA256 Credential=key\/20260101\/auto\/s3\/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=[0-9a-f]{64}$/
    end
  end

  describe "helpers" do
    test "uri_encode/1 uses the unreserved character set" do
      assert SigV4.uri_encode("a b/c?d=e&f") == "a%20b%2Fc%3Fd%3De%26f"
      assert SigV4.uri_encode("你好") == "%E4%BD%A0%E5%A5%BD"
    end

    test "timestamps/1 returns UTC AMZ date and scope date" do
      assert SigV4.timestamps(~U[2013-05-24 00:00:00Z]) == {"20130524T000000Z", "20130524"}
    end

    test "canonical_query/1 sorts by encoded key and value" do
      assert SigV4.canonical_query([{"b", "2"}, {"a", "1"}]) == "a=1&b=2"
      assert SigV4.canonical_query([{"X-Amz-Credential", "a/b"}]) == "X-Amz-Credential=a%2Fb"
    end
  end
end
