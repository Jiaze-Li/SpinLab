exec(open(".exp/common.py").read())

ps = load(4)
heights("busy", ["mixed", "surface", "surface"], 60, 4, 1, 0)
for p in ps: p.kill()
