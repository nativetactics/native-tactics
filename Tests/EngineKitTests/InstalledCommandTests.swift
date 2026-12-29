import XCTest
@testable import NativeTactics

final class InstalledCommandTests: XCTestCase {
    let base = ["--cli","--rebuild-installed","/Applications/Fake Game.app","--title","0123456789ABCDEF",
                "--local-package","v458752","--out","/private/tmp/results"]
    func testModeIsExplicitAndStrict() throws {
        let options=try InstalledRebuild.Options.parse(base,testBuild:false)
        XCTAssertEqual(options.version,"v458752")
        XCTAssertNil(options.engine)
        XCTAssertTrue(InstalledRebuild.isRequested(base))
        for other in [["--cli","--setup-status"],["--cli","--base","file","--out","dir"],["--cli","--self-test"]] {
            XCTAssertFalse(InstalledRebuild.isRequested(other))
        }
        let override=base+["--engine-path","/work/source"]
        XCTAssertEqual(try InstalledRebuild.Options.parse(override,testBuild:true).engine,"/work/source")
        XCTAssertThrowsError(try InstalledRebuild.Options.parse(override,testBuild:false))
        XCTAssertThrowsError(try InstalledRebuild.Options.parse(base,testBuild:true))
        XCTAssertEqual(try InstalledRebuild.Options.parse(Array(base[0...2])+Array(base[7...8])+Array(base[3...6]),testBuild:false),options)
    }

    func testNeverRunsOtherActionsOrPassesOverrides() {
        for extra in ["--reset-setup","--install-build-modules","--setup-keys","--library-add","--remote-list",
                      "--cloud-restore","--secure-migrate","--self-test","--name","--mac-sign","--nt-prior-app",
                      "--base","--keys","--update","--dlc","--title","--work","--package","--out","--data-dir"] {
            XCTAssertEqual(CLI.run(base + [extra,"changed"]),64,extra)
            var switched=base
            switched[5]=extra
            XCTAssertEqual(CLI.run(switched),64,extra)
        }
        for args in [base + ["--out"],["--cli","--local-package","v0"],
                     ["--cli","--rebuild-installed=any","--setup-status"],Array(base.dropLast())] {
            XCTAssertEqual(CLI.run(args),64)
        }
    }

    func testRejectsAmbiguousNamesAndVersions() {
        let bad:[Int:[String]]=[
            2:[".","/A.app/","C.app","/A/B/../C.app","/x//b.app","/x\tb.app","/base{work}.app","/x"],
            4:["0123456789abcdef","0000000000000000","001","X123456789ABCDEF"],
            6:["1.0.7","v0458752","v+1","v4294967296","v-1"],
            8:["","./out","/","/tmp/\n","/tmp/../other","/tmp/{base}","--keys"]]
        for (index,names) in bad {
            for name in names {
                var args=base
                args[index]=name
                XCTAssertThrowsError(try InstalledRebuild.Options.parse(args,testBuild:false),"\(index)")
            }
        }
    }

    func testSameModuleIdentifiersDoNotImplySameProfile() {
        let a="build\tv262144\t1.0.4\tmain=111\tsdk=222\n"
        let b="build\tv458752\t1.0.7\tmain=111\tsdk=222\n"
        let choice="package\tv458752\n"
        let body=a+b+choice
        XCTAssertTrue(InstalledRebuild.profileAgrees(body,version:"v458752",display:"1.0.7"))
        XCTAssertFalse(InstalledRebuild.profileAgrees(body,version:"v262144",display:"1.0.4"))
        XCTAssertFalse(InstalledRebuild.profileAgrees(body,version:"v458752",display:"1.0.4"))
        for invalid in [a+choice,b,body+b,body+choice,a+b+"package\tv0\n",b+"package\tv458752\tother\n"] {
            XCTAssertFalse(InstalledRebuild.profileAgrees(invalid,version:"v458752",display:"1.0.7"))
        }
    }
}
