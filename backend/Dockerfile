FROM elixir:1.19.3-otp-28-slim AS build

RUN apt-get update && apt-get install -y --no-install-recommends build-essential ca-certificates git \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /build
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod --check-locked && mix deps.compile
COPY config config
COPY lib lib
COPY priv priv
RUN mix compile && mix release

FROM debian:bookworm-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl libgcc-s1 libssl3 libstdc++6 locales python3 poppler-utils ffmpeg \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --home-dir /app --no-create-home kura
WORKDIR /app
ENV LANG=C.UTF-8 PORT=4000
COPY --from=build --chown=kura:kura /build/_build/prod/rel/kura ./
USER kura
EXPOSE 4000
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD curl --fail --silent --show-error "http://127.0.0.1:${PORT}/health/live" >/dev/null || exit 1
CMD ["/app/bin/kura", "start"]
