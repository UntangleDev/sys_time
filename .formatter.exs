# Used by "mix format"
[
  locals_without_parens: [temporal_schema: 2, drift_tests: 2],
  export: [locals_without_parens: [temporal_schema: 2]],
  inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"]
]
