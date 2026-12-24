# Design

## Decisions

1. **`claude-manager-panel-name-function` defaults to `claude-manager-naming-effective-name`** and `claude-manager-startup` stops setting it. Rejected: setting it at startup only if it holds the old default, because it would still override a user who chose that function.
   - `claude-manager-panel-default-name` is kept as an alternative the user can choose.
2. **`claude-manager-host-eat.el` sets the backend function only if it is nil.** It stays a `defvar`: making it an option is another change.

## Risks / Trade-offs

- [The panel must be able to call the naming function when loaded on its own] → The panel loads the module that defines it, or it is autoloaded; no circular dependency may be introduced.
