import std;
import os;
import gooseyacc_graphql from ".";

fn assert_ok(src: const u8[:]) {
    var d = gooseyacc_graphql::GqlDoc { .. };
    let ok, err = gooseyacc_graphql::parse_graphql(src, d);
    if !ok {
        write_stderr(str("expected valid GraphQL, got error: ", err, "\n"));
        assert(false);
    }
}

fn assert_bad(src: const u8[:]) {
    var d = gooseyacc_graphql::GqlDoc { .. };
    let ok, _ = gooseyacc_graphql::parse_graphql(src, d);
    assert(!ok);
}

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var d = gooseyacc_graphql::GqlDoc { .. };
        let ok, err = gooseyacc_graphql::parse_graphql(src, d);
        if !ok {
            write_stderr(str(err, "\n"));
            exit(1);
        }
        exit(0);
    }

    assert_ok("{ hero { name friends { name } } }");
    assert_ok("query GetUser($id: ID! = \"1\") @cached { user(id: $id) { ... on User { name } } }");
    assert_ok("\"Schema desc\" type Query implements Node & Entity { field(arg: [Int!] = [1, 2]): String @deprecated }");
    assert_ok("directive @auth(role: Role = ADMIN) repeatable on FIELD_DEFINITION | OBJECT");
    assert_bad("fragment on on User { id }");
    assert_bad("{ field(arg: $var) } \"desc\" extend type Foo { a: Int }");
    assert_bad("extend type Empty");
    assert_bad("type Bad { f(a: Int = $var): Int }");
    assert_bad("directive @bad on NOT_A_LOCATION");
    print("graphql smoke tests passed!");
}
