# temenos

> Manage sandboxed sessions from a host shell. Use Ctrl+Alt+N in omp to cycle network policy and Ctrl+Alt+M to toggle memory.

- Inspect the image, running sessions, port mappings and current policies:

`temenos status`

- Open a shell inside the warm VM:

`temenos shell`

- Start omp without wiki access and restrict network access to model traffic:

`omp --no-memory --net=llm-only`

- Let a session see another project from the start, to read it or also change it:

`omp --add ~/src/{{project}}:{{ro|rw}}`

- Run an eval on a copy of this project, without your instructions, skills, dotfiles or earlier transcripts:

`omp --blind --cow -p "{{prompt}}"`

- Work on macOS itself, for Xcode and other Mac-only builds:

`omp --darwin`

- Change the network policy for one running session:

`temenos net {{llm-only|off|open}} {{session-id}}`

- Let one running session read all private repos, push and open pull requests, or take that back:

`temenos github {{ro:all|rw|ro|off}} {{session-id}}`

- Forward an explicit host or tailnet service (such as a local database) into the session:

`omp --service={{localhost:5432}}`

- Bring a file into the active session:

`temenos in {{path}}`

- Run a Bulla-attested host Nix check, build, or switch from inside a session:

`temenos-host {{nix-check|nix-build|nix-switch}} --summary "{{reason}}"`

- Build the guest image and programs for the installed configuration:

`temenos prepare`
