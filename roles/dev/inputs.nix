# The inputs in flake.lock. A host that took this role as a flake input would
# copy these revisions into its own lock and keep them until that was updated
# too.
#
# Each input resolves with its own upstream lock, so `follows` in flake.nix would
# have no effect here.
let
  lock = builtins.fromJSON (builtins.readFile ./flake.lock);

  fetch =
    name:
    let
      node = lock.nodes.${name};
      ref = removeAttrs node.locked [
        "lastModified"
        "revCount"
      ];
    in
    if node.flake or true then
      builtins.getFlake (builtins.flakeRefToString ref)
    else
      builtins.fetchTree node.locked;
in
builtins.mapAttrs (_: fetch) lock.nodes.${lock.root}.inputs
