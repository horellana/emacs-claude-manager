# Spec Delta

## ADDED Requirements

### Requirement: Attention indicator in the mode line
The system SHALL offer an indicator in the mode line, disabled by default, with the number of sessions that wait for an answer from the user (PERMISSION or CONFIRM) and the number in DONE. A count of zero MUST NOT be shown, and with both at zero the indicator MUST NOT take up any space. It SHALL be updated at the same time as the panel, without the panel having to be open.

#### Scenario: Disabled by default
- **WHEN** the user loads the package and one of their sessions asks for a permission
- **THEN** the mode line does not change

#### Scenario: A session asks for a permission
- **GIVEN** the indicator enabled, the panel closed and a session in WORKING
- **WHEN** the session moves to PERMISSION
- **THEN** within at most 1 second the mode line shows one session waiting

#### Scenario: Paused operation
- **GIVEN** the indicator enabled
- **WHEN** an operation on a session is paused in CONFIRM
- **THEN** that session is counted as waiting, whatever its state

#### Scenario: Waiting and finished sessions
- **GIVEN** the indicator enabled
- **WHEN** there are one session in PERMISSION, two in DONE and one in WORKING
- **THEN** the mode line shows one waiting and two finished, told apart

#### Scenario: Nothing pending
- **GIVEN** the indicator showing one finished session
- **WHEN** the user visits that session
- **THEN** the indicator disappears

#### Scenario: Session that ends or is removed
- **GIVEN** the indicator showing one waiting session
- **WHEN** that session ends, or its row disappears from the panel
- **THEN** the indicator disappears

### Requirement: Access to the panel from the indicator
Clicking the indicator SHALL open the panel, and its help text SHALL say in words what each number means.

#### Scenario: Click
- **GIVEN** the indicator showing one waiting session
- **WHEN** the user clicks on it with the main button
- **THEN** the panel opens

### Requirement: Disabling the indicator
Disabling the indicator SHALL remove it from the mode line at once and leave untouched whatever other packages show there.

#### Scenario: Enable and disable
- **GIVEN** a mode line where another package shows information
- **WHEN** the user enables the indicator twice and disables it once
- **THEN** the indicator is gone and the information of the other package is still there
