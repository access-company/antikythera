# Changelog of Interfaces Provided by Antikythera

This file contains the history of **backward-incompatible changes** in interfaces of antikythera
which are exposed to antikythera instance administrators and/or gear developers.

---

- Next minor version release:
    - Upgrade hackney, which `Antikythera.Httpc` uses, from v1.25 to v4.12. The following behaviors of `Antikythera.Httpc` change.
        - A response whose body exceeds `:max_body` results in `{:error, :body_too_large}` instead of `{:error, :response_too_large}`.
        - Redirects with `follow_redirect: true` are followed as follows.
            - 307 and 308 send the same method, headers and body to the new location.
              Previously, a redirect of a request other than GET or HEAD raised an error.
            - 301, 302 and 303 send GET (HEAD for HEAD) without body and without `content-type`, `content-length`,
              `content-encoding` and `transfer-encoding` headers.
            - The request headers are sent to the new location, except that `authorization`, `cookie` and `host` headers
              and the `:basic_auth` and `:cookie` options are not sent to a location of a different scheme, host or port.
            - Exceeding `:max_redirect` (default 5) results in `{:error, {:max_redirect, max_redirect}}`
              instead of `{:error, {:max_redirect_overflow, _}}`.
            - A redirect response without `location` header results in `{:error, :no_location_header}`
              instead of `{:ok, response}` of the redirect response.
            - A redirect to a location whose scheme is not `http` or `https`, or which has no host,
              results in `{:error, {:invalid_redirect_location, location}}`.
            - `{:error, {:invalid_redirection, _}}` is no longer returned.
            - `:max_redirect` must be a non-negative integer when `follow_redirect: true` is given.
        - HTTP/2 is used for HTTPS when the server supports it.
          Concurrent requests to the same host in the same connection pool share one HTTP/2 connection.
            - The number of concurrent requests on the connection is limited by the server (e.g. 128 for AWS ALB).
              Requests beyond it wait for a free stream and result in `{:error, :checkout_timeout}` after `:timeout`.
            - `:max_body` and `:recv_timeout` of a request may be applied to other concurrent requests on the connection.
        - Connection pools no longer limit the number of connections in use.
            - The size of the connection pool of an executor pool limits only the number of idle connections kept for reuse.
            - The number of connections to a host (host and port) is limited to 50 per node across all connection pools.
              Requests beyond it result in `{:error, :checkout_timeout}` after `:timeout`.
            - The `:max` of `AntikytheraCore.Httpc.connection_pool_stats/1` and `default_connection_pool_stats/0`
              is the limit of idle connections.
        - Connections are kept for reuse for 2 seconds instead of 150 seconds. HTTPS connections using HTTP/1.1 are not reused.
        - A `{:file, path}` body is sent by HTTP/1.1 on a new connection which is not taken from the connection pool,
          and the request is not retried when the connection is closed.
- 0.6.0:
    - Upgrade Elixir to v1.15 series.
- 0.5.1:
    - Upgrade Elixir to v1.13 series.
- 0.5.0:
    - Change backend of `mix antikythera_core.generate_release` from `relx` to `mix release`.
        - This requires manual addition of configs for `mix release` and renaming of related environment variables.
    - Upgrade Elixir to v1.11 series.
    - Responses that should not have a body, such as 204, now raise an error if a non-empty body is given.
- 0.4.0:
    - Add a new callback named `health_check_grace_period_in_seconds/0` to `AntikytheraEal.ClusterConfiguration.Behaviour`.
- 0.3.0:
    - Upgrade Elixir to v1.9 series.
    - Strict check of Erlang and Elixir versions is no longer done by antikythera. If an antikythera instance wants to make these versions in sync, it has to check these versions itself.
    - Error handler for invalid executor pool ID is added; log message is no longer automatically emitted.
- 0.2.0:
    - Rate limiting on accesses to async job queues was introduced.
    - `.tool-versions` file was included in hex package. Antikythera fetched from hex.pm should now be properly compiled.
