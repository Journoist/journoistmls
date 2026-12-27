# Security Policy

This repository is a public, independent / community security review package
for the Journoist client-side OpenMLS / E2EE chat crypto wrapper. It is not a
formal paid third-party audit.

## Report a vulnerability privately

Please report suspected vulnerabilities **privately** before publishing
anything:

1. Use GitHub Private Vulnerability Reporting on the
   [`Journoist/journoistmls`](https://github.com/Journoist/journoistmls)
   repository (**Security** tab -> **Report a vulnerability**), or
2. Email **security@journoist.com** (this route is always available).

Include a clear description, the affected file or function, reproduction
steps or a proof of concept, and the impact you believe it has. If you are
unsure whether something is a real issue, report it anyway.

Do not open a public issue, pull request, or social post that describes an
unfixed vulnerability.

## Review rules and safe harbour

- **Do not test against live production servers or real user accounts.**
  This package has no network code. Work from a local copy and synthetic test
  data only.
- Do not attempt to access other people's accounts, devices, messages, or
  data.
- Do not run denial-of-service, spam, or social-engineering attacks.
- Give us a reasonable chance to fix the issue before you publish: we aim for
  a **14 to 30 day patch window** from the time we confirm the report. If a
  fix needs more time, we will tell you and agree on a new date with you.
- We will not pursue legal action, or support action by others, for
  good-faith research on a local copy of this package that follows these
  rules.

## After the fix

You are welcome to publish your write-up after the fix ships. We will credit
you by name or handle in a public Security Hall of Fame, unless you ask us not
to.

Please keep the report private until the fix is released or until we agree
that disclosure is safe.
