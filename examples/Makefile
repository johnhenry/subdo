# Pattern — declarative orchestration with make.
#
# `make report` only re-runs stages whose inputs changed. Each stage is a
# `subdo <agent> think` call — the agent's identity decides which cognition
# tier (filter / interactive / agentic) handles that step. The Makefile
# itself is AI-agnostic.
#
# Usage:
#   make -C examples report
#   make -C examples clean

LOG ?= /var/log/syslog

# Final synthesis is the expensive, judgment-heavy step. judge's
# ~/bin/think is think-pi (Tier 2) by default; install think-claude
# instead if you want it to also propose remediation patches.
report.txt: summary.txt
	subdo agent_judge think "Read $< and produce an exec-ready incident report"

# Filter steps. Bob's ~/bin/think is think-pu (Tier 1, cheap).
summary.txt: anomalies.txt
	subdo agent_bob think "Summarize the anomalies in <= 10 bullets" < $< > $@

anomalies.txt: $(LOG)
	subdo agent_alice think "Extract anomalies, one per line, with timestamp" < $< > $@

.PHONY: report clean
report: report.txt
	@cat report.txt

clean:
	rm -f anomalies.txt summary.txt report.txt
