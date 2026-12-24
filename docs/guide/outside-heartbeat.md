# The outside address and the drill

This page sets up one thing and proves that it works. The thing is a call your
cluster makes every five minutes to an address outside your home, while the
cluster is serving. A small service out there listens for the call. When the
calls stop, that service sends you a message. When you finish, you have set the
address, seen the first call arrive, and run a drill that stops the cluster in
three ways and times each message.

Why this matters: every other alert in Aviary is sent by the cluster, so a
cluster that is down, or cut off from the internet, cannot send it. Only a
service that lives somewhere else can notice that the cluster went quiet.
[The monitoring page](../monitoring-alerting-architecture.md#the-heartbeat)
draws the path.

**Nobody has run this page.** The setup and the drill come from reading
Aviary's manifests, scripts and workflows. Treat each "you know it worked" line
as what the files say should happen, and trust your own screen over this page.
The run on a live installation is a separate piece of work, and a person does
it.

Words such as node, cluster, layer and workflow are explained in
[Concepts](concepts.md).

Names in angle brackets, such as `<name>`, stand in for values this guide
cannot know. Wherever you see one, put your own. Examples use `example.com`
and `192.0.2.x`, which belong to no one.

## Before you begin

- Have a cluster that works. Finish [New cluster](new-cluster.md), including its
  step 11, so that `Verify: Observability` passes.
- Have the repository's Secrets tab open, as in
  [Accounts and values](accounts-and-values.md#how-to-set-a-value).
- Be able to log in to the node and run `sudo` commands there. Step 3 and the
  drill do.
- Know the runner label from step 8 of
  [Prepare a YeetBox](prepare-a-yeetbox.md). `Provision 2` asks for it as `host`.
- Have a pen and paper, or a phone, for the drill. Part of the drill takes Hatch
  down, and Hatch is where you would otherwise write notes.

## How each step says what the writer did

Every step ends with a line that begins "Written from:". It says whether the
person who wrote the step ran it or only read about it. "Read, not run" means
the checks and the messages come from Aviary's own workflows, scripts and
manifests, and nobody has yet seen their output.

Every step on this page is "read, not run". Nothing here ran a workflow, a
script or a command on a cluster.

## What am I doing?

1. Choose the outside service.
2. Make the address, and set the wait to 15 minutes.
3. Set `ALERT_HEARTBEAT_URL` and run `Provision 2`.
4. Know when the call is held back, and what it cannot hear.
5. Run the drill.
6. Fill in the table, and run the drill again before a long absence.

## 1. Choose the outside service

Aviary asks four things of the service that listens for the call. It names no
product, and none is needed.

- **It takes a plain HTTPS GET.** The call has no body and no header. The service
  must accept that, at an address only you know.
- **It complains when the calls stop.** After a wait you can set, with no call
  in that time, it sends a message.
- **It reaches you by a route that does not pass through your home.** A message
  that is sent to a chat room on your own cluster, or to an email address your
  own cluster hosts, is lost in the very fault it exists to report. Use a phone
  number, or an email address kept by someone else.
- **It runs on none of what it listens for.** It must not run on your cluster,
  your network or your YeetBox. A small machine at another place will do. A free
  tier of a monitoring service, or a small rented server you run a listener on,
  both qualify. Neither is required, and no account is needed beyond whatever the
  one you choose asks.

You know it worked when you can name the service, the route its message takes to
you, and where it runs, and none of the three passes through your home.

Written from: read, not run.

## 2. Make the address, and set the wait to 15 minutes

In the service, make one thing to listen for. Most services call it a check or a
monitor. It gives you an address to call. This page calls it
`<heartbeat address>`. Treat it as a password: it often carries a secret in its
path, and anyone who has it can pretend to be your cluster. Aviary prints it
nowhere, and you should not paste it into a chat or a ticket.

Set the wait to **15 minutes**. The wait is how long the service lets the calls
stop before it sends a message. The cluster calls every five minutes, so:

- A shorter wait sends a message for one slow run. A call that is missed once,
  with nothing wrong, would reach you as a fault.
- A person is then told **10 to 15 minutes after a fault**. A fault can start
  just after a call, which leaves the full 15 minutes, or just before the next
  one, which leaves 10.

Set the route to you, so that the message reaches your phone.

You know it worked when the service lists the check, with a wait of 15 minutes,
and shows it as waiting for a first call.

Written from: read, not run.

## 3. Set ALERT_HEARTBEAT_URL and run Provision 2

The address goes in as one secret, then `Provision 2` carries it to the cluster.

1. In your repository, open Settings, then Secrets and variables, then Actions,
   then the **Secrets** tab. Choose New repository secret. Name it
   [`ALERT_HEARTBEAT_URL`](../values.md#ALERT_HEARTBEAT_URL), exactly, and paste
   `<heartbeat address>` as the value. It is on the Secrets tab, not Variables. A
   value on the wrong tab reads as empty.
2. Choose Actions, then **Provision 2: Seed secrets**, then Run workflow:

   | Field | What to type |
   |---|---|
   | `host` | The runner label. |
   | `ip_address` | Leave it blank. `parameters-only` does not use it. |
   | `stage` | `parameters-only`. This writes the parameter tree and does not touch the bootstrap Secret. |
   | `parameter_prefix` | Leave it blank. |
   | `preflight_only` | Leave it unticked. |
   | `values_from_caller` | Leave it unticked. |

3. Wait for the first call. The cluster reads its secrets from the parameter tree
   once an hour, so **the first call can take up to an hour to arrive.** To skip
   the wait, log in to the node and run this. It asks the cluster's secrets
   operator to read the address again:

   ```
   sudo k3s kubectl -n observability annotate externalsecret alert-heartbeat force-sync=$(date +%s) --overwrite
   ```

   The caller is a CronJob, a job the cluster starts on a timer. It picks the
   address up on its next five-minute run.

**An installation made from an older release needs the new release's
`Provision 2` caller.** A caller lists each secret by name, so an older caller
does not pass `ALERT_HEARTBEAT_URL` at all, and the run seeds nothing. Move to the
newer release first, by the steps in
[How do I move to a newer release?](your-repository.md#how-do-i-move-to-a-newer-release),
then run `Provision 2`.

You know it worked when the run of `Provision 2` is green and has the line
`Secrets synced in <N> min.`, and then **the outside service shows a call.** That
second part is the proof. `Verify: Observability` has a row, "Heartbeat: address
set, last run succeeded", and it can pass while no call is made, for a reason the
next step gives. Trust the outside service, not the row.

To look at the cluster's side as well, run these on the node. The first lists the
Secret. The second shows the CronJob, whose LAST SCHEDULE column should read a few
minutes ago:

```
sudo k3s kubectl -n observability get secret alert-heartbeat
sudo k3s kubectl -n observability get cronjob heartbeat
```

The newest run's log says what it did. It never holds the address:

```
sudo k3s kubectl -n observability logs job/<newest heartbeat job>
```

It is safe to run again. It writes the parameter again with the same value.
Changing the address later is the same steps.

Written from: read, not run.

## 4. Know when the call is held back, and what it cannot hear

**The call is held back when the cluster is not serving.** A held-back run logs
one line saying why, and ends as a success. The run is not at fault: the
service outside is meant to notice the missing call. The cluster holds the call
back in these cases:

- No address is set. Nothing is asked and nothing is sent.
- The ingress gives no HTTP answer. The ingress is the part that takes the
  traffic from your network and hands it to each service in the cluster. Without
  it, no page opens.
- Hatch is installed, and its `/health/ready` page does not answer 200 through the
  ingress with a valid certificate. That is what a person opening Hatch would
  see. **A Hatch certificate from the staging issuer holds the call back.** The
  staging issuer makes certificates for testing, and nothing trusts them. If you
  proved a new certificate setup against staging, as the comments in Hatch's
  certificate file describe, the calls stop until the real issuer's certificate is
  in place.
- The cluster's name service gives no clear answer about whether Hatch is
  installed. Not knowing holds the call back.

An installation without Hatch makes the call whenever the ingress answers.

A call the outside address refuses is different. It fails the run, and after 30
minutes with no success `HeartbeatCallFailing` sends one alert, by the ordinary
alert path. That alert goes through your own cluster, so it is a hint and not
the proof.

**What this cannot hear.**

- A fault between a person and the cluster that leaves the way out working. The
  cluster still reaches the outside address, so the calls continue, while you
  cannot reach your own pages from home. A broken name record on your home
  network is one.
- The outside service failing. No message comes, and the silence looks like health.
  The drill below is how you check it.
- A second fault while a first holds the call back. The calls have already
  stopped, so the second one adds nothing you can hear.

Do not read a quiet phone as "the cluster is fine" until the drill has shown you
that your phone rings.

You know it worked when you can say, without looking, which of these three
things the outside service cannot tell you.

Written from: read, not run. Every case is read from the script
`heartbeat.sh` and the alert rules beside it.

## 5. Run the drill

The drill proves the whole path: the cluster stops making its call, the service
outside notices, and a message reaches you, in the time you set. It stops three
things, one at a time:

1. **Hatch**, the application that holds your work.
2. **The ingress**, which is Traefik, in the `kube-system` namespace.
3. **The caller**, the CronJob that makes the call.

Each stop breaks the call a different way, and you learn that each one does.

**Read before you start.**

- **Write on paper or a phone.** Hatch is down for part of the drill. Do not keep
  the times anywhere the drill switches off.
- **Expect more messages than one.** Uptime Kuma and Alertmanager will send
  messages too, and some of them will arrive before the outside service's.
  **Only the outside service's message counts.** The others come from your own
  cluster, which the drill is breaking.
- **Hold Flux off first, at every stop.** Flux is the part that keeps the cluster
  as your repository describes it. It puts back anything you change, within
  minutes. `flux suspend` tells it to leave one layer alone. Each stop below
  suspends the layer that owns what you stop, and each restore resumes it.
- **Allow about 20 minutes per stop.** About 15 minutes of waiting for the message,
  and the rest for the stopping, the putting back and the next call.
- **Do not leave a layer suspended.** The last step checks.
- The ingress stop takes every page down, including `metrics.<domain>`,
  `logs.<domain>` and `status.<domain>`. You have the node's own shell, and that
  is all you need.

Each stop follows the same four steps. Write down the time you stopped it. Wait
for the outside service's message and write down when it arrived. Put it back.
See that calls have started again before the next stop.

Run every command on the node. `flux` and `k3s kubectl` are already there from
[New cluster](new-cluster.md).

### Stop 1: Hatch

An installation with no Hatch skips this stop. Write "not installed" in its row
of the table and go on to stop 2.

Hold Flux off the Hatch layer, then scale Hatch to no copies:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux suspend kustomization hatch
sudo k3s kubectl -n hatch scale deployment hatch-api --replicas=0
```

Write down the time. The calls hold back from the next run, because Hatch's
`/health/ready` page no longer gives 200. Wait for the outside service's message
and write down when it arrived.

Put it back:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux resume kustomization hatch
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux reconcile kustomization hatch
sudo k3s kubectl -n hatch get deployment hatch-api
```

Write down the time when the last command reads `3/3`. Then do the check in
"See that calls have started again", below, before stop 2.

### Stop 2: the ingress

Traefik is k3s's own, and not Flux's. k3s installs it with a chart, and Aviary
keeps only its settings, a `HelmChartConfig` that asks for two copies, in the
`infra-config` layer. Hold Flux off that layer, so that no changed setting
re-renders the chart in the middle of the stop. Then scale Traefik to none:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux suspend kustomization infra-config
sudo k3s kubectl -n kube-system scale deployment traefik --replicas=0
```

Write down the time. The ingress then gives no HTTP answer, so the calls hold
back. Wait for the outside service's message and write down when it arrived.

**Nothing puts Traefik back by itself.** No autoscaler watches it. k3s's own chart
controller acts only when the chart or its config changes, or when k3s restarts.
So you put it back:

```
sudo k3s kubectl -n kube-system scale deployment traefik --replicas=2
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux resume kustomization infra-config
sudo k3s kubectl -n kube-system get deployment traefik
```

Write down the time when the last command reads `2/2`. Then do the check below
before stop 3.

### Stop 3: the caller

Hold Flux off the layer that owns the CronJob, then suspend the CronJob. A
suspended CronJob starts no more runs:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux suspend kustomization observability-config
sudo k3s kubectl -n observability patch cronjob heartbeat -p '{"spec":{"suspend":true}}'
```

Write down the time. No run starts, so no call is made. Wait for the outside
service's message and write down when it arrived.

Put it back:

```
sudo k3s kubectl -n observability patch cronjob heartbeat -p '{"spec":{"suspend":false}}'
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux resume kustomization observability-config
```

Then do the check below.

### See that calls have started again

Do this after every restore and before the next stop. A stop that starts while the
last one is still holding the call back tells you nothing.

1. Run `sudo k3s kubectl -n observability get cronjob heartbeat`. LAST SCHEDULE
   should be new, within the last five minutes. If it is not, wait for the next
   five-minute tick.
2. Read the newest job's log with
   `sudo k3s kubectl -n observability logs job/<newest heartbeat job>`. List the
   jobs with `sudo k3s kubectl -n observability get jobs`. The log should say
   `heartbeat: call made`. A line that says `call held back` says why.
3. Look at the outside service. It should show a new call, and its check should be
   back to healthy.

The log never holds the address.

### When the drill is over

Run this, and make sure that none of the layers reads `suspended`:

```
sudo env KUBECONFIG=/etc/rancher/k3s/k3s.yaml flux get kustomizations
```

If one does, run `flux resume kustomization <name>` for it.

You know it worked when each stop produced a message from the outside service, on
your phone, and each came inside the time you set. The messages from Uptime Kuma
and Alertmanager are not the proof.

Written from: read, not run. The commands come from the manifests' own names for
each layer, namespace, Deployment and CronJob. Whether Flux would undo a suspended
CronJob was not tested, and that is why the layer is held off first. That k3s
leaves Traefik down comes from reading its comments, and it was not seen.

## 6. Fill in the table, and run it again before a long absence

Fill in one row for each stop. Copy the table onto paper, or into a note on your
phone, before you start. This one is empty on purpose, because the times belong
to your installation and not to this page.

| Stop | Stopped at | Message arrived | Minutes | Restored at |
|---|---|---|---|---|
| Hatch | | | | |
| The ingress | | | | |
| The caller | | | | |

"Minutes" is the gap between the first two columns. It should be between 10 and
15, for the wait you set. Much more means the route to you is slow, or the wait is
longer than you meant. Much less means the wait is shorter than you meant.

**Run the drill again before a long absence**: a holiday, a trip, any stretch when
nobody will look at the cluster. A message path that worked last year can have
broken since, through a phone number that changed, an account that lapsed or a
filter that learned to hide the message. The drill is the one way to know.

You know it worked when the table has a time in every box you did not skip.

Written from: read, not run.

## What if it fails?

- **The outside service shows no call after an hour.** Check, on the node, that
  the Secret exists with `sudo k3s kubectl -n observability get secret
  alert-heartbeat`. If it does not, `ALERT_HEARTBEAT_URL` did not reach the
  parameter tree. Check that it is on the Secrets tab, spelled exactly, and that
  your `Provision 2` caller is the new release's.
- **The Secret exists and the log says `call held back`.** The log names the
  reason. Step 4 lists them. A staging certificate on Hatch is the likely one on a
  new installation.
- **The log says `call refused`.** The outside address gave an answer that is not a
  success. Check the address in the service, and set the secret again.
- **No message arrives during a stop.** Check the wait in the outside service, and
  the route to your phone. Send the service's own test message first.
- **A layer still reads `suspended` after the drill.** Resume it with
  `flux resume kustomization <name>`.
- **Traefik does not come back.** Scale it by hand, as in stop 2. If its pods
  still do not start, see `sudo k3s kubectl -n kube-system describe deployment
  traefik`.

## What next?

The next page is [Add a node](add-a-node.md), item 9 in the
[guide's list](README.md#the-pages-in-reading-order).

Written from: this page was written by reading Aviary's heartbeat manifests and
script, its alert rules, its secret map and the `Provision 2` workflow. No
workflow, script or command was run, so every statement about what a run prints
or does comes from reading. The run on a live installation is not done.
