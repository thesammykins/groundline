# AGENTS.md

[README.md](README.md) says what Groundline does, how to build it and what is easy to get wrong. Read it first.

## Put finished builds on Tachi

Tachi is the Mac that Sammy plans flights on. After you push a change she asked for to the Mac app, build that commit with `App/build.sh` and put it in `/Applications` there without waiting for her to ask.

- Check that Groundline is closed and Tachi is unlocked, and check both again in the same command that replaces the app. Stop if either check fails. Then wait, and tell Sammy which build is ready.
- Don't quit Groundline or restart it to make room. She may have a plan open that she hasn't saved.
- Keep a copy of the app you replace. Leave her plans and settings alone.
- The version number is the same in every build, so compare the installed app with the one you built by its SHA-256, and tell her the commit.
