GAMES := port-calder hardlight bramble-bound orbit-golf prism-smash lumen-drift vintage/relic-runner vintage/ember-isle vintage/nova-lancer vintage/deep-delve rift-ring apex-loop quarter-turn lantern-watch pulse-lanes rimfall oak-gambit quiet-deal brass-tilt night-parcel twin-wicks

all:
	@for g in $(GAMES); do $(MAKE) -C $$g || exit 1; done

clean:
	@for g in $(GAMES); do $(MAKE) -C $$g clean || exit 1; done

.PHONY: all clean
