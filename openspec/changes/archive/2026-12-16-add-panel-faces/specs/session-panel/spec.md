## ADDED Requirements

### Requirement: State color according to the attention it asks for
The state cell SHALL be shown with its own face per state: PERMISO as an error in bold, TERMINÓ as a success in bold, TRABAJANDO without color, ESPERA and MUERTA dimmed, and MUERTA (conexión) as a warning. In PERMISO and TERMINÓ rows the name MUST be in bold.

#### Scenario: Session that asks for permission
- **GIVEN** a session in PERMISO
- **WHEN** the user looks at the panel
- **THEN** the state cell uses the PERMISO face, which inherits from `error`
- **AND** the name of the row is in bold

#### Scenario: Session that finished
- **GIVEN** a session in TERMINÓ
- **WHEN** the user looks at the panel
- **THEN** the state cell uses the TERMINÓ face, which inherits from `success`
- **AND** the name of the row is in bold

#### Scenario: Session working or waiting
- **GIVEN** a session in TRABAJANDO and another in ESPERA
- **WHEN** the user looks at the panel
- **THEN** the TRABAJANDO state has no color of its own and the ESPERA state is dimmed
- **AND** the name of neither of them is in bold

#### Scenario: Session dead because of connection loss
- **GIVEN** a remote session MUERTA because the connection was lost
- **WHEN** the user looks at the panel
- **THEN** the `MUERTA (conexión)` cell uses the warning face

### Requirement: Dimmed rows for dead sessions
All the cells of a MUERTA session SHALL be dimmed, including the state one, except the state cell of a MUERTA (conexión), which keeps its warning.

#### Scenario: Dead session
- **GIVEN** a MUERTA session with tags, context and a remote host
- **WHEN** the user looks at the panel
- **THEN** all the cells of its row are dimmed

#### Scenario: Session dead because of the connection
- **GIVEN** a session MUERTA because of connection loss
- **WHEN** the user looks at the panel
- **THEN** the state cell is shown as a warning and the rest of the row is dimmed

### Requirement: Differentiated secondary columns
In sessions that are not dead, the secondary columns SHALL be shown as follows: Tags and Herr. with their own faces; Tiempo and `local` dimmed; a remote host with its own face; the `*` mark of WT in bold; `—`, `…` and empty cells dimmed; the `?` of WT and of Host as a warning. In PERMISO, the tool MUST be shown as an error.

#### Scenario: Local and remote host
- **GIVEN** a local session and another on host `build`
- **WHEN** the user looks at the panel
- **THEN** `local` is dimmed and `build` uses the remote host face

#### Scenario: Tool that asks for permission
- **GIVEN** a session in PERMISO whose current tool is `Bash`
- **WHEN** the user looks at the panel
- **THEN** the `Bash` cell uses the error face

#### Scenario: Failed worktrees computation
- **GIVEN** a session whose worktrees computation failed and shows `2 625M?`
- **WHEN** the user looks at the panel
- **THEN** the `?` mark uses the warning face and the value `2 625M` has no color of its own

#### Scenario: Session inside a worktree
- **GIVEN** a session whose WT cell is `2 625M*`
- **WHEN** the user looks at the panel
- **THEN** the `*` mark is in bold

#### Scenario: Context without data
- **GIVEN** a session without finished turns
- **WHEN** the user looks at the panel
- **THEN** the context cell `—` is dimmed

### Requirement: Context used thresholds
The context cell SHALL be shown as a warning from a low threshold and as an error from a high threshold, both configurable by the user and by default 70% and 90%. Below the low threshold it MUST have no color of its own.

#### Scenario: Low context
- **GIVEN** a session with context `45%`
- **WHEN** the user looks at the panel
- **THEN** the context cell has no color of its own

#### Scenario: Context at the low threshold
- **GIVEN** the default thresholds and a session with context `70%`
- **WHEN** the user looks at the panel
- **THEN** the context cell uses the warning face

#### Scenario: Context at the high threshold
- **GIVEN** the default thresholds and a session with context `90%`
- **WHEN** the user looks at the panel
- **THEN** the context cell uses the error face

#### Scenario: Custom thresholds
- **GIVEN** the user configured the thresholds at 50% and 80%
- **WHEN** a session has context `60%`
- **THEN** the context cell uses the warning face

### Requirement: Long wait
When a session has been in PERMISO or TERMINÓ for at least a configurable time (5 minutes by default), the time cell SHALL be shown as a warning instead of dimmed. In the other states it MUST stay dimmed.

#### Scenario: Unattended permission
- **GIVEN** a session that moved to PERMISO 6 minutes ago
- **WHEN** the user looks at the panel
- **THEN** the time cell uses the warning face

#### Scenario: Recent permission
- **GIVEN** a session that moved to PERMISO 30 seconds ago
- **WHEN** the user looks at the panel
- **THEN** the time cell is dimmed

#### Scenario: Working for a long time
- **GIVEN** a session in TRABAJANDO for 20 minutes
- **WHEN** the user looks at the panel
- **THEN** the time cell is dimmed

### Requirement: Customizable colors that follow the theme
Each face of the panel SHALL belong to the customization group `claude-manager-faces` and MUST inherit from standard Emacs faces without setting colors of its own, in order to adapt to the active theme. The user MUST be able to change any of them with the native face customization tools.

#### Scenario: Faces without fixed colors
- **WHEN** any face of the `claude-manager-faces` group is inspected
- **THEN** it defines an inheritance and does not define a foreground or background color

#### Scenario: Customization by the user
- **GIVEN** the user changed the color of the PERMISO face
- **WHEN** the panel refreshes
- **THEN** the PERMISO cells are shown with the color chosen by the user

#### Scenario: Theme change
- **GIVEN** the panel open with a light theme
- **WHEN** the user loads a dark theme
- **THEN** the panel colors follow the standard faces of the new theme without restarting the panel

### Requirement: Color is not the only signal
Adding colors MUST NOT change the text of any cell: the state, the values and the `*` and `?` marks can still be read without color, for example in a terminal without colors.

#### Scenario: Text intact
- **GIVEN** a session in PERMISO with context `92%`
- **WHEN** the text of its row is read without properties
- **THEN** it is identical to what the panel showed before colors were added

### Requirement: Explanatory tooltips
The state, context and worktrees cells SHALL show, on hover, a text that explains their value, such as "62 % del contexto usado" or "2 worktrees, 625M; la sesión está dentro de uno".

#### Scenario: Context tooltip
- **GIVEN** a session with context `62%`
- **WHEN** the user hovers over the cell
- **THEN** they see a text explaining that it is the percentage of context used in the last turn

#### Scenario: Worktrees tooltip with a failure
- **GIVEN** a session whose WT cell ends in `?`
- **WHEN** the user hovers over the cell
- **THEN** they see a text explaining that the last computation failed and that the value is the last known one
