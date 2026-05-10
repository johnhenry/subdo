# Pattern — declarative orchestration with make.
#
# `make report` only re-runs stages whose inputs changed. Each stage is a
# `subdo <agent> agent-think` call — the agent's identity decides which cognition
# tier (filter / interactive / agentic) handles that step. The Makefile
# itself is AI-agnostic.
#
# Usage:
#   make -C examples report
#   make -C examples clean

LOG ?= /var/log/syslog

# Final synthesis is the expensive, judgment-heavy step. judge's
# ~/bin/agent-think is agent-think-pi (Tier 2) by default; install agent-think-claude
# instead if you want it to also propose remediation patches.
report.txt: summary.txt
	subdo agent_judge agent-think "Read $< and produce an exec-ready incident report"

# Filter steps. Bob's ~/bin/agent-think is agent-think-pu (Tier 1, cheap).
summary.txt: anomalies.txt
	subdo agent_bob agent-think "Summarize the anomalies in <= 10 bullets" < $< > $@

anomalies.txt: $(LOG)
	subdo agent_alice agent-think "Extract anomalies, one per line, with timestamp" < $< > $@

.PHONY: report clean
report: report.txt
	@cat report.txt

clean:
	rm -f anomalies.txt summary.txt report.txt
