import sys
base,rev=sys.argv[1:3]
D=base+'/Sources/Backroom/'
p=open(rev+'/Sources/Backroom/SelfTest/PerfTest.swift').read().replace('store.sessionLists','store.localSessionLists')
m=open(rev+'/Sources/Backroom/SelfTest/SelfTest.swift').read()
a=m.index('    static let fakeProvider'); b=m.index('    // MARK: Pictures')
open(D+'SelfTest.swift','w').write(p+"\n@MainActor enum SelfTest {\n static var timer: Timer?\n static func run(dir: String) { runPerfTest(dir) }\n"+m[a:b]+'}\n')
