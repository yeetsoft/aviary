# Your repository

Your installation runs from a private repository of your own on GitHub. This
page walks you through making it, and says what each file in it is for. When
you finish, you will have two private repositories, and you will know which
files in them you may change and which you may not.

Words such as YeetBox, node and cluster are explained in
[Concepts](concepts.md).

Two names stand in for values this guide cannot know:

- `<owner>/<repo>` is where Aviary itself lives on GitHub: the repository that
  publishes the releases you install from.
- `<tag>` is the release of Aviary you are installing, such as the newest one
  on its releases page. A release is a numbered version, and its tag is the
  name GitHub gives it.

## What am I making?

You make two repositories, both private, both yours.

- The first holds the files that run your install: the workflows you start from
  the Actions tab, and the pointers that tell the cluster where to read Aviary
  from.
- The second holds a few settings that the cluster's image automation rewrites
  by itself. Image automation is the part that notices a new version of a
  program and updates the setting that names it. Keeping those rewrites out of
  the first repository keeps your own history readable.

You do not write any of these files. Each Aviary release carries a starter, an
archive that holds all of them, ready to use.

## How do I create the first repository?

1. Create an empty private repository on GitHub.
2. Download the starter archive from the release you are installing.
3. Unpack it, commit everything except `site/`, and push.
4. Create the second private repository from the contents of `site/`.
5. Find where variables and secrets go.

### 1. Create an empty private repository

On GitHub, choose New repository. Pick any name you like. Set it to
**Private**. Leave "Add a README file", "Add .gitignore" and "Choose a
license" unticked, so that the repository starts empty.

You know it worked when the repository's page says "Private" next to its name
and offers to help you set up the repository, because it holds nothing yet.

### 2. Download the starter archive

Open the releases page of `<owner>/<repo>` and choose the release you are
installing. Under its assets, download `aviary-starter-<tag>.tar.gz`.

You know it worked when the file name you have carries the tag of the release
you chose. Every file in the archive is written for that one release, so a
starter from a different release installs a different release.

### 3. Unpack it, commit everything except `site/`, and push

Unpack the archive. A `.tar.gz` file is a compressed bundle; on Windows 10 and
later, macOS and Linux, this command in a terminal unpacks it:

```
tar -xzf aviary-starter-<tag>.tar.gz
```

It makes one folder, `aviary-starter-<tag>/`. Everything you need is inside
it. Do not unpack into a folder that already holds other work.

The contents of that folder are your first repository, with one exception. The
`site/` folder belongs to the second repository, so it must not go into the
first. Copy everything in the folder except `site/` into a clone of the empty
repository, commit it, and push it. Keep `site/` aside for step 4.

You know it worked when two things are true. The repository's file list on
GitHub shows `.github`, `deploy`, `scripts` and `README.md`, and no `site`.
And its Actions tab lists the callers by their workflow names, for example
"Provision 0: New node VM". If the Actions tab is empty, the `.github`
folder did not go up.

### 4. Create the second private repository from the contents of `site/`

Make another empty private repository, the same way as in step 1. Put the
contents of `site/` in it, so that its root, not a folder called `site`, holds
the two files. Commit and push.

You know it worked when the second repository's root shows
`image-tags.yaml` and `kustomization.yaml`.

You do not need to do anything else with it yet. A later page asks for its
address, which goes in a setting called `SITE_REPO_URL`. The page you are
reading does not explain it further.

### 5. Find where variables and secrets go

Your install reads its settings from the first repository. Open it on GitHub
and choose Settings, then Secrets and variables, then Actions.

You know it worked when you see two tabs there, **Secrets** and **Variables**.
The next sections explain why there are two. Do not fill either in yet:
"Accounts and values" lists every name and says which tab each belongs on.

The next page, [Prepare a YeetBox](prepare-a-yeetbox.md), is where you register the computer that
runs your workflows. Do not start it from here.

## What is each file for?

The starter holds four kinds of thing. Three are written by Aviary and one is
yours.

- A **caller** is a workflow file in `.github/workflows/`, named after the
  Aviary workflow it runs. Its one job runs Aviary's workflow of that name at
  your release tag, and passes it your inputs and secrets by name. It is what
  makes "Provision 0" appear on your Actions tab.
- A **pointer** is a file in `deploy/cluster/`, one for each layer of the
  platform. A layer is one self-contained part of what the cluster runs, such
  as the monitoring or the database. A pointer tells the cluster's deployment
  tool, Flux, to build that layer from Aviary's own copy of it rather than from
  a copy in your repository. `deploy/cluster/aviary-source.yaml` is the
  source those pointers name: Aviary, at your release tag.
- The **root resource list** is `deploy/cluster/kustomization.yaml`. It is the
  list Flux reads first. It names the source, the pointers, and any layer of
  your own you add beside them. It is the one file of the three kinds that is
  yours to edit, and no later starter replaces it.
- The **pin** is the release tag your installation runs. It is written in the
  `uses:` line of each caller and in `aviary-source.yaml`, and the starter
  writes both. A tag is exact and never moves, so what you run is exactly what
  that release's notes describe. Pinning is why your installation never
  changes under you: it changes when you change the pin, and not before.

The starter also holds `scripts/k3s/README.md`, which keeps the folder where
your two value files go, and a `README.md` that says the same things as this
section.

## Why must I never edit a caller or a pointer?

The next release's starter replaces every caller and every pointer, whole. Any
edit you made would be lost the day you move to it, and you would not be told.

If you want a change in one, the change belongs in Aviary, where it is
reviewed once and reaches everyone. Or it belongs in a file of your own
beside it, such as a layer you add to the root resource list.

There is one addition that is not an edit: a caller whose workflow also runs
on a timer carries a commented-out `schedule:` with a note saying where it
goes. You may fill it in. When you replace that caller with a newer one, put
your schedule back.

## How do I move to a newer release?

A newer release comes with its own starter. You do not rebuild your repository;
you replace the files that are Aviary's and keep the ones that are yours.

1. Read that release's notes, and that release's values page, `docs/values.md`
   at the new tag, before you change anything. A caller passes each secret by
   name. If the new release no longer declares a name your caller passes, the
   caller breaks until the line is dropped, and the values page is where you
   see what changed.
2. Download `aviary-starter-<tag>.tar.gz` for the new tag and unpack it.
3. Replace your `.github/workflows/` and every file in `deploy/cluster/` except
   `kustomization.yaml` with the new starter's. Delete any caller or pointer
   that the new starter does not have, because Aviary dropped it.
4. Compare the new `deploy/cluster/kustomization.yaml` with yours. Add any
   pointer it names that yours lacks. Leave your own layers alone.
5. Put back the `schedule:` on any caller where you had one.
6. Leave `site/` and `scripts/k3s/` as they are. Commit and push.

The starter's own `README.md` has the same steps, in case you are reading it
from the folder.

## What are the two tabs, and why does it matter which I use?

Under Settings, Secrets and variables, Actions, GitHub keeps two separate
stores:

- **Variables** are settings that are shown as written. A workflow's log prints
  them in full, so a variable is never a credential.
- **Secrets** are hidden. GitHub masks a secret's value wherever it would
  appear in a log, and shows it to nobody after you save it.

Each name Aviary reads belongs on exactly one of the two. If you save a value
on the wrong tab, the workflow looks on the right tab, finds nothing, and
reads an empty value. **It does not say anything is wrong.** The run goes on
with a blank, and fails later for a reason that does not point back here.

"Accounts and values" lists every name and says which tab it goes on. One you
will meet there is `INSTALLATION_SECRETS_JSON`, which goes on the **Secrets**
tab.

## How do secrets reach Aviary's workflows from my account?

Aviary's account is not yours. Your repository's workflows can use Aviary's
because Aviary is public, but GitHub honours the shorthand `secrets: inherit`
only between repositories in one organisation or enterprise. Across accounts
it passes no secrets.

So the callers in the starter do not use it. Each passes every secret the
platform reads by name. The secrets that are true of your installation alone,
and that Aviary does not know to name, go together in a single secret called
`INSTALLATION_SECRETS_JSON`: one JSON object, written as name and value pairs.
A JSON object is text in the form `{"name": "value"}`.

## Why is my installation not a public copy of Aviary?

Aviary is public so that your repository's workflows can read it. That does
not mean your installation should be public, and it is not a fork or a copy of
Aviary. Keep it private for two reasons:

- A run's log prints your variables. Those include your domain and the
  addresses of your machines. In a public repository, anyone can read every
  log.
- The runner on your YeetBox runs as a Windows Administrator. A runner is the
  program that takes work from GitHub and runs it on your own computer. A
  runner with those rights should take work from a private repository only,
  because whoever can start a run in the repository can run commands as an
  Administrator on that machine.

That is why steps 1 and 4 say Private.
