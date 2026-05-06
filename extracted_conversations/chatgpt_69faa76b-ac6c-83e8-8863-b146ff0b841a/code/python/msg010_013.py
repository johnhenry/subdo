def allowed(agent, message):
    # stub policy
    if "rm -rf" in message:
        return False
    return True
