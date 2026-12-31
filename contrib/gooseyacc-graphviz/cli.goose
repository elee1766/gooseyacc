import std;
import os;
import gooseyacc_graphviz from ".";

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var doc = gooseyacc_graphviz::DotDoc { .. };
        let ok, err = gooseyacc_graphviz::parse_dot(src, doc);
        if !ok {
            write_stderr(str(err, "\n"));
            exit(1);
        }
        exit(0);
    }

    // Smoke tests covering official Graphviz DOT grammar features
    let samples = [
        "digraph G { a -> b -> c [color=red, label=\"hi\"]; }",
        "strict graph U { node [shape=box]; a -- { b c } [weight=2.5]; }",
        "DiGraph \"My Graph\" {\n  /* block */ // line\n  # preproc\n  rankdir=LR;\n  subgraph cluster_0 {\n    label=<<TABLE BORDER=\"0\"><TR><TD>hello &amp; world</TD></TR></TABLE>>;\n    n1:p1:ne -> n2:sw [label=\"a\" + \"b\", style=dashed; color=\"#ff00aa\"];\n  }\n}",
        "digraph { 1 -> -2.5 -> .75; café -> 日本語; }",
        "graph G1 { a -- b } digraph G2 { c -> d }",
    ];
    for s in samples {
        var doc = gooseyacc_graphviz::DotDoc { .. };
        let ok, err = gooseyacc_graphviz::parse_dot(s, doc);
        assert(ok);
        let root = gooseyacc_graphviz::dot_root(doc);
        assert(root != null);
        if root { assert(gooseyacc_graphviz::walk_dot(root) > 0); }
        let snap = to_bytes(doc.nodes);
        let restored, rok = from_bytes<gooseyacc_graphviz::DotNode..[>..]>(snap);
        assert(rok && restored.len == doc.nodes.len);
        var w: u64[>..] = [];
        w.resize(doc.roots.len, 0);
        gooseyacc_graphviz::par_walk_dot(doc.roots, w);
        for v in w { assert(v > 0); }
    }

    // Invalid DOT rejection tests (including directed/undirected edge mismatches)
    for bad in [
        "",
        "digraph G { a -- b; }",
        "graph G { a -> b; }",
        "digraph G { a -> ; }",
        "digraph G { label=\"unterminated; }",
        "digraph G { label=<<TABLE><TR>; }",
        "digraph G { /* unterminated }",
        "notagraph G { a -> b }",
    ] {
        var doc = gooseyacc_graphviz::DotDoc { .. };
        let ok, _ = gooseyacc_graphviz::parse_dot(bad, doc);
        assert(!ok);
    }

    print("graphviz smoke tests passed!");
}
