# Security

dmux is an independent, modified version of cmux. This page is about dmux only.

## Reporting a vulnerability

Use GitHub's private form: [Report a vulnerability](https://github.com/devondragon/cmux/security/advisories/new).
Only the maintainer of dmux and the people they add can read it. You need a
GitHub account.

Do not open a public issue for a vulnerability. Everyone running dmux would
learn about it before there is a fix, and dmux runs your shell.

Say what you can:

- What an attacker can do, and what they need to start (a local account, a
  malicious escape sequence, a crafted repository, a hostile server on the other
  end of `cmux ssh`, a paired Mac).
- The dmux version, and whether you downloaded or built it.
- Steps or a proof of concept. A rough one is fine.

Use test accounts and redact credentials, personal data, and unrelated terminal
contents. Do not send live tokens or private keys.

You do not need a CVSS score or a written-up advisory. A paragraph that says
"a workspace name containing this string runs the rest of it as a command" is a
complete report.

If the problem is also in official cmux, please report it to
[its makers](https://github.com/manaflow-ai/cmux/blob/main/SECURITY.md) too.
Problems in cmux Cloud, its website and its accounts belong only there: dmux
doesn't run those services.

## What happens next

One person maintains dmux in their spare time, so there is no fixed response
time. If a report holds up, it gets fixed and named in the release notes. You
are credited by name or handle unless you would rather not be.

## Scope

dmux is a terminal, so a lot of alarming-looking behavior is the job: it runs
the commands you type, it runs your shell config, and it runs agents you have
told it to run. These count as vulnerabilities:

- Terminal output that runs code without the user asking: an escape sequence, a
  file name, a git branch name, a pasted string, an agent's output.
- Anything that leaks credentials or tokens outside the machine.
- Authentication and authorization mistakes in `cmux ssh`, the relay, or the
  link between paired Macs.
- Privilege escalation through the update path or the installed helpers.

These do not: dmux running a command that you typed, a shell config that does
something surprising, an agent doing something you approved, or a paired Mac
running commands in a terminal, which is what pairing allows.

## Supported versions

Security fixes go into the next dmux release. Older releases don't get them.

## Security documentation

- [Threat model outline](docs/security/threat-model.md): assets, trust boundaries,
  threats, and limits of the protections.
