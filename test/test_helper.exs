# The `:rust` interop test shells out to `cargo`; it's excluded from the normal
# run. Enable it with `mix test --include rust`.
ExUnit.start(exclude: [:rust])
