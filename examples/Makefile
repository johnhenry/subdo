# Pattern 14 — declarative orchestration with make.
#
# `make report` only re-runs stages whose inputs changed. The Makefile is
# the orchestration engine; subdo+pu.sh do the cheap filter steps; subdo+pi
# does the synthesis stage where multi-step reasoning actually pays off.
#
# Usage:
#   make -C examples report
#   make -C examples clean

LOG ?= /var/log/syslog

# Final synthesis is the expensive, judgment-heavy step → pi.
report.txt: summary.txt
	subdo agent_judge pi "Read $< and produce an exec-ready incident report"

# Filter steps → pu.sh in --pipe mode (clean stdout).
summary.txt: anomalies.txt
	subdo agent_bob pu.sh --pipe "Summarize the anomalies in <= 10 bullets" < $< > $@

anomalies.txt: $(LOG)
	subdo agent_alice pu.sh --pipe "Extract anomalies, one per line, with timestamp" < $< > $@

.PHONY: report clean
report: report.txt
	@cat report.txt

clean:
	rm -f anomalies.txt summary.txt report.txt
