# Guide for agents

| Your task | Do this |
|---|---|
| Set up mail between agents for a person | Follow [PROMPT.md](PROMPT.md) from the first section to the last |
| Change this repository | Build, test and lint as in [README, Build and test](README.md#build-and-test), and keep the rules below |

## Setting up for a person

Use only `commline setup` and the commands of `PROMPT.md`. Never edit a mailbox or an instruction file yourself and
never open a token file. A question that a command asks in a terminal is answered by the person, in their own terminal.

## Changing this repository

- Write the failing test first, then the code. Keep each commit small.
- The repository is public: no personal data, no private paths, no secrets, in code, tests, documents or commit
  messages. Everything is in English.
- Source dependencies point inward; the two families of programs do not depend on each other.
- Do not add a dependency.
