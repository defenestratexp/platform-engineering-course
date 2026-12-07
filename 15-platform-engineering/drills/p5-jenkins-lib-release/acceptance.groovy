// Acceptance test for p5-jenkins-lib-release. verify.sh runs it in the groovy:4.0-jdk21
// image against a tagged copy of your library:
//     groovy -cp <lib>/src acceptance.groovy <lib> <old|new>
// "old" checks the v1.x API every existing Jenkinsfile uses; "new" adds the notifyOn API
// and the deprecation. vars/ steps run in a tiny fake pipeline (env, currentBuild, echo,
// error, notifyNtfy as closures), the same idea as JenkinsPipelineUnit.
import com.example.platform.Ntfy

def lib = args[0], mode = args[1]
def failures = []
def check = { String what, boolean ok -> if (!ok) failures << what }

def runStep = { Map cfg, String status, String prev ->
    def calls = [], echoes = []
    def b = new Binding()
    b.setVariable('env', [JOB_NAME: 'job', BUILD_NUMBER: '7', BUILD_URL: 'http://jenkins/job/7/'])
    b.setVariable('currentBuild', [currentResult: status, durationString: '1.2 sec and counting',
                                   previousBuild: prev ? [currentResult: prev] : null])
    b.setVariable('echo', { m -> echoes << m.toString() })
    b.setVariable('error', { m -> throw new IllegalStateException("error(): " + m) })
    b.setVariable('notifyNtfy', { Map m -> calls << m })
    def script = new GroovyShell(this.class.classLoader, b).parse(new File(lib, 'vars/notifyJenkinsBuild.groovy'))
    def thrown = null
    try { cfg == null ? script.call() : script.call(cfg) } catch (Throwable t) { thrown = t }
    [calls: calls, echoes: echoes, thrown: thrown]
}
def deprecationEcho = { r -> r.echoes.any { it.toLowerCase().contains('deprecated') } }

// ---- the v1 API, at every tag ----
[['SUCCESS', 'SUCCESS', true, false], ['SUCCESS', 'FAILURE', true, true], ['SUCCESS', null, true, false],
 ['FAILURE', 'FAILURE', true, true], ['UNSTABLE', 'SUCCESS', true, true], ['SUCCESS', 'SUCCESS', false, true],
 ['ABORTED', null, false, true]].each { c, p, flag, want ->
    check("Ntfy.shouldNotify('$c', '$p', $flag) should be $want", Ntfy.shouldNotify(c, p, flag) == want)
}
check("Ntfy.presentation('FAILURE') should be [tag:x, priority:high]", Ntfy.presentation('FAILURE') == [tag: 'x', priority: 'high'])

def r = runStep(null, 'SUCCESS', 'SUCCESS')
check("notifyJenkinsBuild(): green after green should not notify (sent ${r.calls.size()}; ${r.thrown ?: 'ok'})", r.thrown == null && r.calls.size() == 0)
r = runStep(null, 'FAILURE', 'SUCCESS')
check("notifyJenkinsBuild(): a failure should notify once with priority high (${r.calls}; ${r.thrown ?: 'ok'})",
      r.thrown == null && r.calls.size() == 1 && r.calls[0].priority == 'high')
r = runStep([onlyOnStatusChange: false], 'SUCCESS', 'SUCCESS')
check("notifyJenkinsBuild(onlyOnStatusChange: false) must still work: notify on green after green (${r.thrown ?: r.calls.size()})",
      r.thrown == null && r.calls.size() == 1)
r = runStep([onlyOnStatusChange: true], 'SUCCESS', 'FAILURE')
check("notifyJenkinsBuild(onlyOnStatusChange: true): a recovery should notify (${r.thrown ?: r.calls.size()})",
      r.thrown == null && r.calls.size() == 1)

if (mode == 'new') {
    // ---- the notifyOn API ----
    def table = [
        change : [['SUCCESS', 'SUCCESS', false], ['SUCCESS', 'FAILURE', true], ['SUCCESS', null, false], ['FAILURE', 'FAILURE', true]],
        always : [['SUCCESS', 'SUCCESS', true], ['SUCCESS', null, true], ['FAILURE', 'FAILURE', true]],
        failure: [['SUCCESS', 'SUCCESS', false], ['SUCCESS', 'FAILURE', false], ['FAILURE', 'SUCCESS', true],
                  ['UNSTABLE', null, true], ['ABORTED', 'SUCCESS', true]],
    ]
    table.each { mode2, rows ->
        rows.each { c, p, want ->
            def got
            try { got = Ntfy.shouldNotify(c, p, mode2) } catch (Throwable t) { got = t.class.simpleName }
            check("Ntfy.shouldNotify('$c', '$p', '$mode2') should be $want, got $got", got == want)
        }
    }
    def threw = null
    try { Ntfy.shouldNotify('SUCCESS', 'SUCCESS', 'sometimes') } catch (IllegalArgumentException e) { threw = e }
    check("Ntfy.shouldNotify(..., 'sometimes') should throw IllegalArgumentException", threw != null)

    def old = Ntfy.getMethod('shouldNotify', String, String, boolean.class)
    check("the boolean shouldNotify overload should carry @Deprecated", old.isAnnotationPresent(Deprecated))

    r = runStep([notifyOn: 'failure'], 'SUCCESS', 'FAILURE')
    check("notifyJenkinsBuild(notifyOn: 'failure'): a recovery should not notify (${r.thrown ?: r.calls.size()})", r.thrown == null && r.calls.size() == 0)
    r = runStep([notifyOn: 'always'], 'SUCCESS', 'SUCCESS')
    check("notifyJenkinsBuild(notifyOn: 'always'): green after green should notify (${r.thrown ?: r.calls.size()})", r.thrown == null && r.calls.size() == 1)
    check("notifyJenkinsBuild(notifyOn: ...) should not print a deprecation warning", !deprecationEcho(r))
    r = runStep([onlyOnStatusChange: false], 'SUCCESS', 'SUCCESS')
    check("notifyJenkinsBuild(onlyOnStatusChange: ...) should echo a warning containing 'deprecated'", deprecationEcho(r))
    r = runStep([onlyOnStatusChange: false, notifyOn: 'failure'], 'FAILURE', null)
    check("notifyJenkinsBuild with both onlyOnStatusChange and notifyOn should call error() and send nothing",
          r.thrown != null && r.calls.isEmpty())
    r = runStep([notifyOn: 'sometimes'], 'FAILURE', null)
    check("notifyJenkinsBuild(notifyOn: 'sometimes') should call error() and send nothing", r.thrown != null && r.calls.isEmpty())
}

if (failures) {
    failures.each { System.err.println("  - " + it) }
    System.exit(1)
}
println "acceptance ($mode): ok"
