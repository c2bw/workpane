# The local backend shares four command slots across all test cases.
ExUnit.start(exclude: [:ssh_integration], max_cases: 4)
Ecto.Adapters.SQL.Sandbox.mode(Workpane.Repo, :manual)
