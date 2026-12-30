# models

> A switch installs controls, not model weights. Close sessions using a model before removing it. The separate GGUF download on amarna uses hf.

- Check enabled models and local files offline:

`models status`

- Download dictation or local chat on an enabled host:

`models pull {{parakeet|glimmer}}`

- Download all enabled models managed by this command:

`models pull`

- Remove local model weights after confirmation:

`models remove {{parakeet|glimmer}}`

- Read dictation shortcuts, provider behavior and GGUF instructions:

`fleet-doc fleet`
