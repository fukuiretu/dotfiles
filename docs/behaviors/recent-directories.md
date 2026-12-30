# Recent directories picker

Approved scenarios for jumping to a recently visited directory.

1. Given recorded visited directories exist, when the action is opened, then a list appears ordered from most recently visited, and the current directory is not shown.
2. Given the list is shown, when a directory is picked, then the current pane runs `cd` into that directory.
3. Given a recorded directory has been deleted, when the action is opened, then it is not shown in the list.
4. Given there is no record yet, when the action is opened, then a message says there is no record.
