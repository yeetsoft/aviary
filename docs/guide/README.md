# The Aviary guide

This guide takes you from nothing to a working home cloud, one page at a
time. It is for someone who can follow written steps and use a web browser. You
do not need to be an engineer, and you do not need to have run a cluster
before.

When you reach the end, you will have three pages open in your browser:

- `metrics.<domain>`, the charts that show how your machines are doing.
- `logs.<domain>`, the place every machine's written record is collected.
- `status.<domain>`, a page that says what is up and what is down.

`<domain>` stands for the domain you own. Wherever this guide writes it, you
put your own.

## The pages, in reading order

Read them in this order. A page that is not written yet is listed as plain
text; it becomes a link when it lands.

1. [Concepts](concepts.md) — what a YeetBox, a node and a cluster are.
2. [Before you start](before-you-start.md) — what you need to have ready.
3. [Your repository](your-repository.md) — the private repository your install runs from, and what each file in it is for.
4. [Prepare a YeetBox](prepare-a-yeetbox.md) — turn a fresh computer into a YeetBox your workflows can run on.
5. [Build a node](build-a-node.md) — build your first node on a prepared YeetBox, and prepare its data disk.
6. [Accounts and values](accounts-and-values.md) — create each outside account the platform uses, and set every variable and secret.
7. [New cluster](new-cluster.md) — install k3s and Flux on your node, bring the cluster up, and open its dashboards, log search and uptime page.
8. [The outside address and the drill](outside-heartbeat.md) — set the address your cluster calls every five minutes, so that a service outside your home tells you when the calls stop, and prove it with a drill.
9. [Add a node](add-a-node.md) — join a second or third server or a worker to the cluster, and raise its settings to match.
10. [What stays manual](what-stays-manual.md) — every step the automation leaves to you, and every account it needs from outside, with the reason for each.

Start with Concepts. Every later page uses its words without explaining them
again.
