# Obelisk with Home Manager

With Obelisk available as a flake input named `obelisk`, add this module to
your Home Manager configuration. The example assumes the configuration receives
`inputs` through `extraSpecialArgs`.

```nix
{ inputs, ... }:
{
  imports = [ inputs.obelisk.homeManagerModules.default ];
  programs.obelisk.enable = true;
}
```

| Option under `programs.obelisk` | Default | Effect |
| --- | --- | --- |
| `cli.enable` | `true` | Install the `obelisk` command |
| `skill.enable` | `true` | Link the skill at `~/.agents/skills/obelisk` |
| `app.enable` | `true` where packaged | Install the desktop app |

Set any component to `false` to skip it. With all three off, the module installs
nothing. Explicitly enabling the desktop app on an unsupported platform fails
when Home Manager evaluates the configuration.
