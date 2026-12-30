# temenos

> Manage sandboxed sessions from a host shell. Use Ctrl+Alt+N in omp to cycle network policy and Ctrl+Alt+M to toggle memory.

- Inspect the image, running sessions, port mappings and current policies:

`temenos status`

- Open a shell inside the warm VM:

`temenos shell`

- Start omp without wiki access and restrict network access to model traffic:

`omp --no-memory --net=llm-only`

- Change the network policy for one running session:

`temenos net {{llm-only|off|open}} {{session-id}}`

- Bring a file into the active session:

`temenos in {{path}}`

- Build the guest image for the installed configuration:

`temenos prepare`
