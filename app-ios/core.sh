# The files of the Mac app that the iPhone app compiles too: the allow list, the hub client and the session rules.
# build.sh and test.sh read this list.
CORE=()
for name in HubURL LanPins RoutePick Models HubClient Config Routes Machines SessionInfo Wire; do
  CORE+=("app-mac/Sources/BrainHubCore/$name.swift")
done
