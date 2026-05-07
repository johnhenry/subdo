task = os.environ.get("AGENT_TASK")

home = os.path.expanduser("~")
prompt = open(f"{home}/.prompt").read()
