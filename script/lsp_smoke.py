#!/usr/bin/env python3
"""Exercise Jiang's stdio LSP lifecycle, overlays, versions, and diagnostics."""

import json
import subprocess
import sys
import tempfile
from pathlib import Path


def frame(message):
    body = json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body


def responses(data):
    offset = 0
    result = []
    while offset < len(data):
        header_end = data.index(b"\r\n\r\n", offset)
        fields = data[offset:header_end].split(b"\r\n")
        lengths = [int(field.split(b":", 1)[1].strip()) for field in fields
                   if field.lower().startswith(b"content-length:")]
        assert len(lengths) == 1, fields
        body_start = header_end + 4
        body_end = body_start + lengths[0]
        result.append(json.loads(data[body_start:body_end]))
        offset = body_end
    return result


def check_overlay_restore(binary, directory):
    root = Path(directory)
    helper = root / "helper.jiang"
    helper.write_text("public Int answer() { 0 }\n", encoding="utf-8")
    main_uri = (root / "importer.jiang").as_uri()
    helper_uri = helper.as_uri()
    source = 'alias helper = import "./helper.jiang";\nInt main() { helper.answer() }\n'
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": main_uri, "languageId": "jiang",
                                     "version": 1, "text": source}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": helper_uri, "languageId": "jiang",
                                     "version": 1, "text": "public Int wrong() { 0 }\n"}}},
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": main_uri, "version": 2},
                    "contentChanges": [{"text": source}]}},
        {"jsonrpc": "2.0", "method": "textDocument/didClose",
         "params": {"textDocument": {"uri": helper_uri}}},
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": main_uri, "version": 3},
                    "contentChanges": [{"text": source}]}},
        {"jsonrpc": "2.0", "id": 2, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    diagnostics = [item["params"] for item in responses(process.stdout)
                   if item.get("method") == "textDocument/publishDiagnostics"]
    assert len(diagnostics) == 7, diagnostics
    assert diagnostics[0]["uri"] == main_uri and diagnostics[0]["diagnostics"] == []
    assert diagnostics[1]["uri"] == helper_uri and diagnostics[1]["diagnostics"] == []
    assert diagnostics[2]["uri"] == main_uri and diagnostics[2]["version"] == 1
    assert any(item["code"] == "unresolved_value" for item in diagnostics[2]["diagnostics"])
    assert diagnostics[3]["uri"] == main_uri and diagnostics[3]["version"] == 2
    assert diagnostics[3]["diagnostics"], diagnostics[3]
    assert diagnostics[4]["uri"] == helper_uri and diagnostics[4]["diagnostics"] == []
    assert diagnostics[5]["uri"] == main_uri and diagnostics[5]["diagnostics"] == []
    assert diagnostics[6]["uri"] == main_uri and diagnostics[6]["version"] == 3
    assert diagnostics[6]["diagnostics"] == [], diagnostics[6]


def check_package_documents(binary, directory):
    root = Path(directory)
    app = root / "package app"
    dep = root / "package dep"
    app.mkdir()
    dep.mkdir()
    (app / "package.jiang").write_text(
        '#package { name = "lsp_app"; root = "main.jiang"; '
        'dependencies { dep = "../package dep"; } }\n', encoding="utf-8")
    (dep / "package.jiang").write_text(
        '#package { name = "lsp_dep"; root = "lib.jiang"; }\n', encoding="utf-8")
    (dep / "lib.jiang").write_text("public Int answer() { 1 }\n", encoding="utf-8")
    main_text = ('import dep;\nalias helper = import "./helper.jiang";\n'
                 'Int main() { dep.answer() + helper.value() }\n')
    (app / "main.jiang").write_text(main_text, encoding="utf-8")
    good_helper = "public Int value() { 1 }\n"
    (app / "helper.jiang").write_text(good_helper, encoding="utf-8")
    main_uri = (app / "main.jiang").as_uri()
    helper_uri = (app / "helper.jiang").as_uri()
    orphan_uri = (app / "orphan.jiang").as_uri()
    other_uri = (root / "unrelated.jiang").as_uri()

    def open_document(uri, text):
        return {"jsonrpc": "2.0", "method": "textDocument/didOpen",
                "params": {"textDocument": {"uri": uri, "languageId": "jiang",
                                            "version": 1, "text": text}}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        open_document(main_uri, main_text),
        open_document(other_uri, "Int unrelated() { missing }\n"),
        open_document(helper_uri, "public Int wrong() { 1 }\n"),
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": helper_uri, "version": 2},
                    "contentChanges": [{"text": good_helper}]}},
        {"jsonrpc": "2.0", "method": "textDocument/didClose",
         "params": {"textDocument": {"uri": helper_uri}}},
        open_document(orphan_uri, "Int orphan() {"),
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": orphan_uri, "version": 2},
                    "contentChanges": [{"text": "Int orphan() { 1 }\n"}]}},
        {"jsonrpc": "2.0", "id": 3, "method": "textDocument/definition",
         "params": {"textDocument": {"uri": orphan_uri},
                    "position": {"line": 0, "character": 5}}},
        {"jsonrpc": "2.0", "method": "textDocument/didClose",
         "params": {"textDocument": {"uri": orphan_uri}}},
        {"jsonrpc": "2.0", "id": 2, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    items = responses(process.stdout)
    diagnostics = [item["params"] for item in items
                   if item.get("method") == "textDocument/publishDiagnostics"]
    assert [(item["uri"], item.get("version")) for item in diagnostics] == [
        (main_uri, 1), (other_uri, 1), (helper_uri, 1), (main_uri, 1),
        (helper_uri, 2), (main_uri, 1), (helper_uri, None),
        (orphan_uri, 1), (orphan_uri, 2), (orphan_uri, None),
    ], diagnostics
    assert diagnostics[0]["diagnostics"] == [], diagnostics[0]
    assert diagnostics[1]["diagnostics"], diagnostics[1]
    assert diagnostics[2]["diagnostics"] == [], diagnostics[2]
    assert diagnostics[3]["diagnostics"], diagnostics[3]
    assert diagnostics[4]["diagnostics"] == [], diagnostics[4]
    assert diagnostics[5]["diagnostics"] == [], diagnostics[5]
    assert diagnostics[6]["diagnostics"] == [], diagnostics[6]
    assert diagnostics[7]["diagnostics"], diagnostics[7]
    assert diagnostics[8]["diagnostics"] == [], diagnostics[8]
    assert diagnostics[9]["diagnostics"] == [], diagnostics[9]
    definition = next(item["result"] for item in items if item.get("id") == 3)
    assert definition == {
        "uri": orphan_uri,
        "range": {"start": {"line": 0, "character": 4},
                  "end": {"line": 0, "character": 10}},
    }, definition


def check_broken_package(binary, directory):
    root = Path(directory) / "broken_root"
    root.mkdir()
    (root / "package.jiang").write_text('#package { name = "broken"; root = "main.jiang"; }\n', encoding="utf-8")
    (root / "main.jiang").write_text('Int main() {\n', encoding="utf-8")
    uri = (root / "orphan.jiang").as_uri()
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1,
                                     "text": "Int orphan() { missing }\n"}}},
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": uri, "version": 2},
                    "contentChanges": [{"text": "Int orphan() { 1 }\n"}]}},
        {"jsonrpc": "2.0", "id": 2, "method": "textDocument/definition",
         "params": {"textDocument": {"uri": uri}, "position": {"line": 0, "character": 5}}},
        {"jsonrpc": "2.0", "id": 3, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False)
    assert process.returncode == 0 and not process.stderr, process.stderr.decode()
    items = responses(process.stdout)
    diagnostics = [item["params"] for item in items if item.get("method") == "textDocument/publishDiagnostics"]
    assert [(item["uri"], item["version"]) for item in diagnostics] == [(uri, 1), (uri, 2)], diagnostics
    assert [item["code"] for item in diagnostics[0]["diagnostics"]] == ["unresolved_value"], diagnostics
    assert diagnostics[0]["diagnostics"][0]["range"]["start"] == {"line": 0, "character": 15}, diagnostics
    assert diagnostics[1]["diagnostics"] == [], diagnostics
    assert next(item["result"] for item in items if item.get("id") == 2)["uri"] == uri


def check_semantics(binary, directory):
    root = Path(directory)
    helper = root / "semantic helper.jiang"
    helper.write_text("public Int answer() { 0 }\n", encoding="utf-8")
    main_uri = (root / "semantic main.jiang").as_uri()
    helper_uri = helper.as_uri()
    source = 'alias helper = import "./semantic helper.jiang";\nInt main() { helper.answer() }\n'
    column = source.splitlines()[1].index("answer")
    position = {"line": 1, "character": column}
    document = {"uri": main_uri}

    def request(identifier, method, at=position):
        return {"jsonrpc": "2.0", "id": identifier, "method": method,
                "params": {"textDocument": document, "position": at}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": main_uri, "languageId": "jiang",
                                     "version": 1, "text": source}}},
        request(2, "textDocument/definition"),
        request(3, "textDocument/hover"),
        request(4, "textDocument/definition", {"line": 1, "character": column - 1}),
        request(5, "textDocument/hover", {"line": 99, "character": 0}),
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": helper_uri, "languageId": "jiang",
                                     "version": 1, "text": "public Int wrong() { 1 }\n"}}},
        request(6, "textDocument/definition"),
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": helper_uri, "version": 2},
                    "contentChanges": [{"text": "public Int answer() { 1 }\n"}]}},
        request(7, "textDocument/definition"),
        {"jsonrpc": "2.0", "method": "textDocument/didClose",
         "params": {"textDocument": {"uri": helper_uri}}},
        request(8, "textDocument/definition"),
        {"jsonrpc": "2.0", "id": 9, "method": "textDocument/hover",
         "params": {"textDocument": document}},
        {"jsonrpc": "2.0", "id": 10, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    items = responses(process.stdout)
    by_id = {item["id"]: item for item in items if "id" in item}
    capabilities = by_id[1]["result"]["capabilities"]
    assert capabilities["definitionProvider"] and capabilities["hoverProvider"]
    target = {"uri": helper_uri,
              "range": {"start": {"line": 0, "character": 11},
                        "end": {"line": 0, "character": 17}}}
    assert by_id[2]["result"] == target, by_id[2]
    assert by_id[3]["result"]["contents"] == {
        "kind": "plaintext", "value": "Int answer()"
    }, by_id[3]
    assert by_id[4]["result"] is None and by_id[5]["result"] is None
    assert by_id[6]["result"] is None, by_id[6]
    assert by_id[7]["result"] == target, by_id[7]
    assert by_id[8]["result"] == target, by_id[8]
    assert by_id[9]["error"]["code"] == -32602
    assert by_id[10]["result"] is None


def check_completion(binary, directory):
    root = Path(directory)
    helper = root / "completion helper.jiang"
    helper.write_text("public Int value() { 0 }\n", encoding="utf-8")
    uri = (root / "completion main.jiang").as_uri()
    header = 'alias helper = import "./completion helper.jiang";\n'
    header += "/// Computes a local value.\n"
    header += "Int local_helper() { 0 }\n"

    def source(local_name, expression):
        return (header + "Int compute(Int param_count) {\n"
                + f"    Int {local_name} = 1;\n"
                + f"    {expression}\n}}\n")

    def position(expression):
        return {"line": 5, "character": 4 + len(expression)}

    def request(identifier, expression):
        return {"jsonrpc": "2.0", "id": identifier, "method": "textDocument/completion",
                "params": {"textDocument": {"uri": uri}, "position": position(expression)}}

    def change(version, local_name, expression):
        return {"jsonrpc": "2.0", "method": "textDocument/didChange",
                "params": {"textDocument": {"uri": uri, "version": version},
                           "contentChanges": [{"text": source(local_name, expression)}]}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1,
                                     "text": source("local_count", "loc")}}},
        request(2, "loc"),
        change(2, "local_count", "par"),
        request(3, "par"),
        change(3, "local_count", "hel"),
        request(4, "hel"),
        change(4, "other_count", "oth"),
        request(5, "oth"),
        change(5, "other_count", "loc"),
        request(6, "loc"),
        change(6, "other_count", "helper."),
        request(7, "helper."),
        change(7, "local_count", "Int selected = loc"),
        request(10, "Int selected = loc"),
        change(8, "local_count", "local_count"),
        {"jsonrpc": "2.0", "id": 8, "method": "textDocument/definition",
         "params": {"textDocument": {"uri": uri},
                    "position": {"line": 5, "character": 7}}},
        {"jsonrpc": "2.0", "id": 11, "method": "textDocument/hover",
         "params": {"textDocument": {"uri": uri},
                    "position": {"line": 5, "character": 7}}},
        {"jsonrpc": "2.0", "id": 12, "method": "textDocument/hover",
         "params": {"textDocument": {"uri": uri},
                    "position": {"line": 4, "character": 10}}},
        {"jsonrpc": "2.0", "id": 9, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
    assert by_id[1]["result"]["capabilities"]["completionProvider"]["triggerCharacters"] == ["."]

    def labels(identifier):
        return {item["label"] for item in by_id[identifier]["result"]}

    assert {"local_count", "local_helper"} <= labels(2), by_id[2]
    first_items = {item["label"]: item for item in by_id[2]["result"]}
    assert first_items["local_count"]["kind"] == 6, first_items["local_count"]
    assert first_items["local_count"]["detail"] == "Int local_count", first_items["local_count"]
    assert first_items["local_helper"]["kind"] == 3, first_items["local_helper"]
    assert first_items["local_helper"]["documentation"] == {
        "kind": "markdown", "value": "Computes a local value."
    }, first_items["local_helper"]
    assert "param_count" in labels(3), by_id[3]
    assert "helper" in labels(4), by_id[4]
    assert "other_count" in labels(5) and "local_count" not in labels(5), by_id[5]
    assert "local_helper" in labels(6) and "local_count" not in labels(6), by_id[6]
    assert "value" in labels(7), by_id[7]
    assert "local_count" in labels(10), by_id[10]
    assert by_id[8]["result"] == {
        "uri": uri,
        "range": {"start": {"line": 4, "character": 8},
                  "end": {"line": 4, "character": 19}},
    }, by_id[8]
    assert by_id[11]["result"]["contents"] == {
        "kind": "plaintext", "value": "Int local_count"
    }, by_id[11]
    assert by_id[12]["result"]["contents"] == by_id[11]["result"]["contents"], by_id[12]
    assert by_id[9]["result"] is None


def check_lexical_completion(binary, directory):
    uri = (Path(directory) / "lexical.jiang").as_uri()
    text = """Int compute(Int local_param, Int? input) {
    Int local_outer = local_param;
    for Int local_index in 0..2 {
        assert(local_index >= 0);
    }
    Fn<Int, Int> add = { local_arg => local_arg + local_outer };
    if input is .some(local_match) {
        Int local_inner = local_outer;
        Bool local_outer = true;
        assert(local_outer);
        return local_inner + local_match;
    } else {
        assert(local_outer >= add(0));
    }
    guard input is .some(local_guard) else { return local_param; }
    return local_outer + local_guard;
}
Int main() { compute(1, null) }
"""

    def complete(identifier, fragment):
        before, after = fragment.split("|")
        line, = (i for i, value in enumerate(text.splitlines()) if before + after in value)
        character = text.splitlines()[line].index(before + after) + len(before)
        return {"jsonrpc": "2.0", "id": identifier, "method": "textDocument/completion",
                "params": {"textDocument": {"uri": uri}, "position": {"line": line, "character": character}}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1, "text": text}}},
        complete(2, "Int local_outer = local_|param"),
        complete(3, "assert(local_|outer);"),
        complete(4, "return local_inner + local_|match"),
        complete(5, "else { return local_|param"),
        complete(6, "return local_outer + local_|guard"),
        complete(9, "assert(local_|index"),
        complete(10, "=> local_|arg"),
        complete(11, "assert(local_|outer >="),
        {"jsonrpc": "2.0", "method": "textDocument/didSave", "params": {"textDocument": {"uri": uri}}},
        complete(7, "return local_outer + local_|guard"),
        {"jsonrpc": "2.0", "id": 8, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=True)
    items = responses(process.stdout)
    assert not process.stderr, process.stderr.decode()
    for item in items:
        if item.get("method") == "textDocument/publishDiagnostics":
            assert not item["params"]["diagnostics"], item
    results = {item["id"]: item["result"] for item in items if "id" in item}

    def labels(identifier):
        return [item["label"] for item in results[identifier]]

    outer = {"local_param", "local_outer"}
    assert labels(2) == ["local_param"], results[2]
    assert set(labels(9)) == outer | {"local_index"}, results[9]
    assert set(labels(10)) == outer | {"local_arg"}, results[10]
    assert set(labels(11)) == outer, results[11]
    assert set(labels(3)) == outer | {"local_inner", "local_match"}, results[3]
    assert labels(3).count("local_outer") == 1
    assert next(item for item in results[3] if item["label"] == "local_outer")["detail"] == "Bool local_outer"
    assert set(labels(4)) == set(labels(3)), results[4]
    assert set(labels(5)) == outer, results[5]
    for identifier in (6, 7):
        assert set(labels(identifier)) == outer | {"local_guard"}, results[identifier]
        assert next(item for item in results[identifier] if item["label"] == "local_outer")["detail"] == "Int local_outer"


def check_dot_completion(binary, directory):
    root = Path(directory)
    (root / "dot helper.jiang").write_text(
        "public Int answer() { 1 }\n"
        "Int hidden() { 2 }\n"
        "public struct Imported { public Int value; }\n", encoding="utf-8")
    uri = (root / "dot main.jiang").as_uri()
    header = ('alias helper = import "./dot helper.jiang";\n'
              'struct User {\n'
              '    Int id;\n'
              '    Bool active = true;\n'
              '    /// Scores the user.\n'
              '    public Int score(self) { 1 }\n'
              '}\n'
              'enum Result { ok(Int), err(Int), }\n')

    def source(expression):
        return (header + 'Int main() {\n'
                '    User user = User(id = 1);\n'
                f'    {expression}\n'
                '    Int after = 1;\n'
                '    return after;\n}\n'
                'User make() { User(id = 1) }\n')

    def completion(identifier, expression, character=None):
        return {"jsonrpc": "2.0", "id": identifier, "method": "textDocument/completion",
                "params": {"textDocument": {"uri": uri},
                           "position": {"line": source(expression).splitlines().index('    ' + expression),
                                        "character": character if character is not None else 4 + len(expression)}}}

    def change(version, expression):
        return {"jsonrpc": "2.0", "method": "textDocument/didChange",
                "params": {"textDocument": {"uri": uri, "version": version},
                           "contentChanges": [{"text": source(expression)}]}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1,
                                     "text": source('user.')}}},
        completion(2, 'user.'),
        completion(10, 'user.'),
        change(2, 'user.ac'), completion(3, 'user.ac'),
        change(3, 'helper.'), completion(4, 'helper.'),
        change(4, 'helper.an'), completion(5, 'helper.an'),
        change(5, 'Result second = .'), completion(6, 'Result second = .'),
        change(6, 'Result second = .e'), completion(7, 'Result second = .e'),
        change(7, 'Result second = .;'),
        completion(8, 'Result second = .;', 4 + len('Result second = .')),
        change(8, 'if (true) { User inner = User(id = 1); } inner.'),
        completion(11, 'if (true) { User inner = User(id = 1); } inner.'),
        change(9, '_ inferred = User(id = 1); inferred.'),
        {"jsonrpc": "2.0", "id": 15, "method": "textDocument/definition",
         "params": {"textDocument": {"uri": uri}, "position": {"line": 9, "character": 10}}},
        completion(12, '_ inferred = User(id = 1); inferred.'),
        completion(13, '_ inferred = User(id = 1); inferred.'),
        {"jsonrpc": "2.0", "id": 14, "method": "textDocument/definition",
         "params": {"textDocument": {"uri": uri}, "position": {"line": 9, "character": 10}}},
        change(10, 'Int x = make().id;'),
        completion(16, 'Int x = make().id;', len('    Int x = make().')),
        {"jsonrpc": "2.0", "id": 9, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}

    def labels(identifier):
        return {item["label"] for item in by_id[identifier]["result"]}

    assert {"id", "active", "score"} <= labels(2), by_id[2]
    assert by_id[10]["result"] == by_id[2]["result"], by_id[10]
    assert "helper" not in labels(2), by_id[2]
    score = next(item for item in by_id[2]["result"] if item["label"] == "score")
    assert score["kind"] == 3 and score["documentation"] == {
        "kind": "markdown", "value": "Scores the user."
    }, score
    assert labels(3) == {"active"}, by_id[3]
    assert {"answer", "Imported"} <= labels(4), by_id[4]
    assert "hidden" not in labels(4) and "user" not in labels(4), by_id[4]
    assert labels(5) == {"answer"}, by_id[5]
    assert labels(6) == {"ok", "err"}, by_id[6]
    assert labels(7) == {"err"}, by_id[7]
    assert all(item["kind"] == 20 for item in by_id[6]["result"]), by_id[6]
    assert labels(8) == {"ok", "err"}, by_id[8]
    assert labels(11) == set(), by_id[11]
    assert {"id", "active", "score"} <= labels(12), by_id[12]
    assert by_id[12]["result"] == by_id[13]["result"]
    assert by_id[15]["result"] is not None, by_id[15]
    assert by_id[14]["result"] == by_id[15]["result"], by_id[14]
    assert {"id", "active", "score"} <= labels(16), by_id[16]
    assert by_id[9]["result"] is None


def check_completion_cache_invalidation(binary, directory):
    uri = (Path(directory) / "completion revision.jiang").as_uri()

    def source(field):
        return (f"struct User {{ Int {field} = 1; }}\n"
                "Int main() { User user = User(); user.\nreturn 0; }\n")

    def completion(identifier):
        return {"jsonrpc": "2.0", "id": identifier, "method": "textDocument/completion",
                "params": {"textDocument": {"uri": uri},
                           "position": {"line": 1, "character": len("Int main() { User user = User(); user.")}}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1, "text": source("a")}}},
        completion(2), completion(3),
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": uri, "version": 2},
                    "contentChanges": [{"text": source("b")}]}},
        completion(4), completion(5),
        {"jsonrpc": "2.0", "id": 6, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
    labels = lambda identifier: {item["label"] for item in by_id[identifier]["result"]}
    assert "a" in labels(2) and "b" not in labels(2), by_id[2]
    assert by_id[3]["result"] == by_id[2]["result"], by_id[3]
    assert "b" in labels(4) and "a" not in labels(4), by_id[4]
    assert by_id[5]["result"] == by_id[4]["result"], by_id[5]


def check_extension_completion(binary, directory):
    root = Path(directory)
    (root / "extension helper.jiang").write_text(
        "public struct Imported { public Int value; }\n"
        "public extend Imported { public Int exported(self) { 1 } }\n"
        "extend Imported { public Int concealed(self) { 2 } }\n", encoding="utf-8")
    uri = (root / "extension main.jiang").as_uri()
    header = ('import dep = "./extension helper.jiang";\n'
              'alias Imported = dep.Imported;\n'
              'struct User { Int id; }\n'
              'extend User { /// Extension member.\n public Int extra(self) { 1 } }\n'
              'struct Other {}\n'
              'extend Other { public Int wrong(self) { 2 } }\n'
              'struct Holder<T> { T value; }\n'
              '@where(T == Int)\n'
              'extend <T> Holder<T> { public Int only_int(self) { 3 } }\n')

    def source(expression):
        return header + 'Int main() {\n' + f'    {expression}\n' + '    return 0;\n}\n'

    def completion(identifier, expression):
        return {"jsonrpc": "2.0", "id": identifier, "method": "textDocument/completion",
                "params": {"textDocument": {"uri": uri},
                           "position": {"line": source(expression).splitlines().index('    ' + expression),
                                        "character": 4 + len(expression)}}}

    def change(version, expression):
        return {"jsonrpc": "2.0", "method": "textDocument/didChange",
                "params": {"textDocument": {"uri": uri, "version": version},
                           "contentChanges": [{"text": source(expression)}]}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1,
                                     "text": source('User user = User(id = 1); user.')}}},
        completion(2, 'User user = User(id = 1); user.'),
        change(2, 'Holder<Int> h = Holder<Int>(value = 1); h.'),
        completion(3, 'Holder<Int> h = Holder<Int>(value = 1); h.'),
        change(3, 'Holder<Bool> h = Holder<Bool>(value = true); h.'),
        completion(4, 'Holder<Bool> h = Holder<Bool>(value = true); h.'),
        change(4, 'Imported item = Imported(value = 1); item.'),
        completion(5, 'Imported item = Imported(value = 1); item.'),
        {"jsonrpc": "2.0", "id": 6, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}

    def labels(identifier):
        return {item["label"] for item in by_id[identifier]["result"]}

    assert {"id", "extra"} <= labels(2), by_id[2]
    assert "wrong" not in labels(2) and "only_int" not in labels(2), by_id[2]
    extra = next(item for item in by_id[2]["result"] if item["label"] == "extra")
    assert extra["kind"] == 3 and extra["documentation"] == {
        "kind": "markdown", "value": "Extension member."
    }, extra
    assert "only_int" in labels(3), by_id[3]
    assert "only_int" not in labels(4), by_id[4]
    assert "exported" in labels(5) and "concealed" not in labels(5), by_id[5]
    assert by_id[6]["result"] is None


def check_hover_documentation(binary, directory):
    uri = (Path(directory) / "hover documentation.jiang").as_uri()
    original = ("/// Adds **one**.\n"
                "Int documented(Int value) { value + 1 }\n"
                "Int plain() { 0 }\n"
                "#doc\nBlock **documentation**.\n#end\nInt block_doc() { 0 }\n"
                "Int main() { documented(plain()) }\n")
    changed = original.replace("Adds **one**.", "Adds **two**.")
    undocumented = original.replace("/// Adds **one**.\n", "")

    def position(text, needle, last=False):
        offset = (text.rindex(needle) if last else text.index(needle)) + 1
        before = text[:offset]
        return {"line": before.count("\n"), "character": len(before.rsplit("\n", 1)[-1])}

    def hover(identifier, text, needle, last=False):
        return {"jsonrpc": "2.0", "id": identifier, "method": "textDocument/hover",
                "params": {"textDocument": {"uri": uri},
                           "position": position(text, needle, last)}}

    def change(version, text):
        return {"jsonrpc": "2.0", "method": "textDocument/didChange",
                "params": {"textDocument": {"uri": uri, "version": version},
                           "contentChanges": [{"text": text}]}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang",
                                     "version": 1, "text": original}}},
        hover(2, original, "documented"),
        hover(3, original, "documented", True),
        hover(4, original, "plain"),
        hover(8, original, "block_doc"),
        change(2, changed),
        hover(5, changed, "documented", True),
        change(3, undocumented),
        hover(6, undocumented, "documented", True),
        {"jsonrpc": "2.0", "id": 7, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
    documented = {"kind": "markdown", "value":
                  "```jiang\nInt documented(Int value)\n```\n\nAdds **one**."}
    assert by_id[2]["result"]["contents"] == documented, by_id[2]
    assert by_id[3]["result"]["contents"] == documented, by_id[3]
    assert by_id[4]["result"]["contents"] == {"kind": "plaintext", "value": "Int plain()"}, by_id[4]
    assert by_id[8]["result"]["contents"] == {
        "kind": "markdown", "value": "```jiang\nInt block_doc()\n```\n\nBlock **documentation**."
    }, by_id[8]
    assert by_id[5]["result"]["contents"]["value"].endswith("Adds **two**."), by_id[5]
    assert by_id[6]["result"]["contents"] == {
        "kind": "plaintext", "value": "Int documented(Int value)"
    }, by_id[6]


def check_imported_hover_documentation(binary, directory):
    root = Path(directory) / "hover import"
    root.mkdir()
    (root / "helper.jiang").write_text(
        "/// Returns **42**.\npublic Int answer() { 42 }\n", encoding="utf-8")
    uri = (root / "main.jiang").as_uri()
    source = 'alias helper = import "./helper.jiang";\nInt main() { helper.answer() }\n'
    answer = source.index("answer") + 1
    before = source[:answer]
    position = {"line": before.count("\n"), "character": len(before.rsplit("\n", 1)[-1])}
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang",
                                     "version": 1, "text": source}}},
        {"jsonrpc": "2.0", "id": 2, "method": "textDocument/hover",
         "params": {"textDocument": {"uri": uri}, "position": position}},
        {"jsonrpc": "2.0", "id": 3, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    for _ in range(2):
        process = subprocess.run(
            [binary, "lsp"], input=b"".join(map(frame, messages)),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
        )
        assert process.returncode == 0, (process.returncode, process.stderr.decode())
        assert not process.stderr, process.stderr.decode()
        by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
        assert by_id[2]["result"]["contents"] == {
            "kind": "markdown", "value": "```jiang\nInt answer()\n```\n\nReturns **42**."
        }, by_id[2]


def check_import_file_definitions(binary, directory):
    root = Path(directory) / "import navigation"
    root.mkdir()
    helper = root / "helper file.jiang"
    helper.write_text("public Int answer() { 42 }\n", encoding="utf-8")
    unused = root / "unused.jiang"
    unused.write_text("public Int unused() { 1 }\n", encoding="utf-8")
    path = root / "main.jiang"
    text = ('// 😀\nalias helper = import "./helper file.jiang";\n'
            'import "./unused.jiang";\nimport std;\n'
            'alias missing = import "./missing.jiang";\n'
            'Int main() { helper.answer() }\n')
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": path.as_uri(), "languageId": "jiang", "version": 1, "text": text}}},
    ]
    positions = [(1, text.splitlines()[1].index('"')),
                 (1, text.splitlines()[1].index('./')),
                 (1, text.splitlines()[1].index('file')),
                 (2, 9), (3, 8), (4, text.splitlines()[4].index('missing.jiang')),
                 (1, 0)]
    for identifier, (line, character) in enumerate(positions, start=2):
        messages.append({"jsonrpc": "2.0", "id": identifier, "method": "textDocument/definition",
                         "params": {"textDocument": {"uri": path.as_uri()},
                                    "position": {"line": line, "character": character}}})
    messages.extend([{"jsonrpc": "2.0", "id": 99, "method": "shutdown"},
                     {"jsonrpc": "2.0", "method": "exit"}])
    for _ in range(2):
        process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False)
        assert process.returncode == 0 and not process.stderr, process.stderr.decode()
        by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
        start = {"line": 0, "character": 0}
        for identifier in range(2, 6):
            target = unused if identifier == 5 else helper
            assert by_id[identifier]["result"] == {"uri": target.as_uri(),
                                                  "range": {"start": start, "end": start}}, by_id[identifier]
        assert by_id[6]["result"]["uri"].endswith("/src/std/std.jiang"), by_id[6]
        assert by_id[7]["result"] is None, by_id[7]
        assert by_id[8]["result"] is None, by_id[8]


def check_directory_modules(binary, directory):
    root = Path(directory).resolve() / "directory modules"
    geometry = root / "geometry" / "math"
    algebra = root / "algebra" / "math"
    geometry.mkdir(parents=True)
    algebra.mkdir(parents=True)
    (root / "package.jiang").write_text(
        '#package { type = .bin; name = "lsp_directory_modules"; root = "main.jiang"; '
        'dependencies { geometry = "geometry/math"; } }\n', encoding="utf-8")
    (geometry / "package.jiang").write_text(
        '#package { type = .module; root = "root.jiang"; }\n', encoding="utf-8")
    geometry_entry = geometry / "root.jiang"
    geometry_entry.write_text(
        'alias impl = import "implementation.jiang";\n'
        'public alias answer = impl.answer;\nalias hidden = impl.hidden;\n', encoding="utf-8")
    (algebra / "package.jiang").write_text(
        '#package { type = .module; root = "root.jiang"; }\n', encoding="utf-8")
    algebra_entry = algebra / "root.jiang"
    algebra_entry.write_text('public Int value() { 2 }\n', encoding="utf-8")
    implementation = geometry / "implementation.jiang"
    implementation_text = 'public Int answer() { 1 }\npublic Int hidden() { 3 }\n'
    implementation.write_text(implementation_text, encoding="utf-8")
    main = root / "main.jiang"
    imports = 'import geometry;\nalias algebra = import "algebra/math";\n'
    main_text = imports + 'Int main() { geometry.answer() }\n'
    main.write_text(main_text, encoding="utf-8")
    blocked_text = 'alias blocked = import "geometry/math/implementation.jiang";\n'
    blocked = root / "blocked.jiang"

    def open_source(path, text):
        return {"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {
            "textDocument": {"uri": path.as_uri(), "languageId": "jiang", "version": 1, "text": text}}}

    def change(path, text):
        return {"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
            "textDocument": {"uri": path.as_uri(), "version": 2}, "contentChanges": [{"text": text}]}}

    def request(identifier, kind, path, line, character):
        return {"jsonrpc": "2.0", "id": identifier, "method": f"textDocument/{kind}", "params": {
            "textDocument": {"uri": path.as_uri()}, "position": {"line": line, "character": character}}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        open_source(main, main_text),
        request(2, "definition", main, 0, len('import ')),
        request(3, "definition", main, 1, imports.splitlines()[1].index('algebra/math')),
        request(4, "definition", main, 2, main_text.splitlines()[2].index('answer')),
        change(main, imports + 'Int main() {\n    geometry.\n    return 0;\n}\n'),
        request(5, "completion", main, 3, len('    geometry.')),
        open_source(blocked, blocked_text),
        request(6, "definition", blocked, 0, blocked_text.index('implementation')),
        open_source(implementation, implementation_text.replace('{ 1 }', '{ "wrong" }')),
        change(implementation, implementation_text),
        {"jsonrpc": "2.0", "id": 7, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False)
    assert process.returncode == 0 and not process.stderr, process.stderr.decode()
    items = responses(process.stdout)
    by_id = {item["id"]: item["result"] for item in items if "id" in item}
    start = {"line": 0, "character": 0}
    for identifier, path in [(2, geometry_entry), (3, algebra_entry)]:
        assert by_id[identifier] == {"uri": path.as_uri(), "range": {"start": start, "end": start}}, by_id
    assert by_id[4]["uri"] == implementation.as_uri(), by_id[4]
    labels = {item["label"] for item in by_id[5]}
    assert "answer" in labels and not ({"hidden", "impl", "info"} & labels), labels
    assert by_id[6] is None, by_id[6]
    diagnostics = [item["params"] for item in items
                   if item.get("method") == "textDocument/publishDiagnostics"]
    blocked_diagnostics = [item for item in diagnostics if item["uri"] == blocked.as_uri()]
    assert len(blocked_diagnostics) == 1, blocked_diagnostics
    assert [item["code"] for item in blocked_diagnostics[0]["diagnostics"]] == ["cross_package_file_import"]
    implementation_diagnostics = [item for item in diagnostics if item["uri"] == implementation.as_uri()]
    assert [item["version"] for item in implementation_diagnostics] == [1, 2], implementation_diagnostics
    assert implementation_diagnostics[0]["diagnostics"] and not implementation_diagnostics[1]["diagnostics"]


def check_method_definitions(binary, directory):
    """同名方法由实际接收者类型选择，点号前的名字仍跳转到局部声明。"""
    uri = (Path(directory) / "method definitions.jiang").as_uri()
    text = """struct User { Int score(self) { 1 } }
struct Admin { Int score(self) { 2 } }
Int main() {
    User user = User();
    Admin admin = Admin();
    return user.score() + admin.score();
}
"""
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "initialized", "params": {}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1, "text": text}}},
    ]
    lines = text.splitlines()
    expected = {}
    for identifier, (reference, name, target) in enumerate([
        ("user.score", "score", 0), ("admin.score", "score", 1), ("user.score", "user", 3),
    ], start=2):
        column = lines[5].index(reference) + reference.index(name) + 1
        messages.append({"jsonrpc": "2.0", "id": identifier, "method": "textDocument/definition",
                         "params": {"textDocument": {"uri": uri}, "position": {"line": 5, "character": column}}})
        start = lines[target].index(name)
        expected[identifier] = {"uri": uri, "range": {
            "start": {"line": target, "character": start},
            "end": {"line": target, "character": start + len(name)},
        }}
    messages.extend([{"jsonrpc": "2.0", "id": 5, "method": "shutdown"},
                     {"jsonrpc": "2.0", "method": "exit"}])
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=True)
    assert not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
    for identifier, target in expected.items():
        assert by_id[identifier]["result"] == target, by_id[identifier]


def check_compiler_source_definitions(binary):
    root = Path(__file__).resolve().parent.parent
    path = root / "src/compiler/diagnostic/reporter.jiang"
    text = path.read_text(encoding="utf-8")
    diagnostics = root / "src/compiler/diagnostic.jiang"
    sources = root / "src/compiler/ir/sources.jiang"
    cases = [
        ("diagnostic.DiagnosticStore& store", "DiagnosticStore", diagnostics, "public struct DiagnosticStore"),
        ("ir.SourceManager& sources", "SourceManager", sources, "public struct SourceManager"),
        ("sources.entry(source_id)", "entry", sources, "public source.SourceInfo entry"),
        ("sources.ensure_source(source_id)", "ensure_source", sources, "public Bool ensure_source"),
    ]
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": path.as_uri(), "languageId": "jiang", "version": 1, "text": text}}},
    ]
    expected = {}
    for identifier, (reference, name, target, declaration) in enumerate(cases, start=2):
        offset = text.index(reference) + reference.index(name)
        prefix = text[:offset]
        position = {"line": prefix.count("\n"), "character": len(prefix.rsplit("\n", 1)[-1])}
        messages.append({"jsonrpc": "2.0", "id": identifier, "method": "textDocument/definition",
                         "params": {"textDocument": {"uri": path.as_uri()}, "position": position}})
        declaration_text = target.read_text(encoding="utf-8")
        start = declaration_text.index(declaration) + declaration.index(name)
        before = declaration_text[:start]
        line = before.count("\n")
        character = len(before.rsplit("\n", 1)[-1])
        expected[identifier] = {"uri": target.as_uri(), "range": {
            "start": {"line": line, "character": character},
            "end": {"line": line, "character": character + len(name)},
        }}
    messages.extend([{"jsonrpc": "2.0", "id": 99, "method": "shutdown"},
                     {"jsonrpc": "2.0", "method": "exit"}])
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False)
    assert process.returncode == 0 and not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
    for identifier, target in expected.items():
        assert by_id[identifier]["result"] == target, by_id[identifier]


def check_definition_reuse(binary, directory):
    root = Path(directory) / "definition reuse"
    root.mkdir()
    helper = root / "helper.jiang"
    original = "public struct Value: Copyable { public Int number; }\n"
    helper.write_text(original, encoding="utf-8")
    main = root / "main.jiang"
    text = ('alias helper = import "./helper.jiang";\n'
            'Int read(helper.Value& value) { value.number }\nInt main() { 0 }\n')
    messages = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}}]
    for path, source in [(main, text), (helper, original)]:
        messages.append({"jsonrpc": "2.0", "method": "textDocument/didOpen",
                         "params": {"textDocument": {"uri": path.as_uri(), "languageId": "jiang",
                                                     "version": 1, "text": source}}})
    expected = {}
    def definition(identifier, path, line, character, target_line):
        messages.append({"jsonrpc": "2.0", "id": identifier, "method": "textDocument/definition",
                         "params": {"textDocument": {"uri": path.as_uri()},
                                    "position": {"line": line, "character": character}}})
        expected[identifier] = {"uri": helper.as_uri(), "range": {
            "start": {"line": target_line, "character": 14},
            "end": {"line": target_line, "character": 19}}}
    for identifier in range(2, 8):
        if identifier % 2 == 0:
            definition(identifier, main, 1, text.splitlines()[1].index("Value"), 0)
        else:
            definition(identifier, helper, 0, 14, 0)
    messages.append({"jsonrpc": "2.0", "method": "textDocument/didChange",
                     "params": {"textDocument": {"uri": helper.as_uri(), "version": 2},
                                "contentChanges": [{"text": "// moved declaration\n" + original}]}})
    definition(8, main, 1, text.splitlines()[1].index("Value"), 1)
    definition(9, helper, 1, 14, 1)
    messages.extend([{"jsonrpc": "2.0", "id": 99, "method": "shutdown"},
                     {"jsonrpc": "2.0", "method": "exit"}])
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False)
    assert process.returncode == 0 and not process.stderr, process.stderr.decode()
    by_id = {item["id"]: item for item in responses(process.stdout) if "id" in item}
    for identifier, target in expected.items():
        assert by_id[identifier]["result"] == target, by_id[identifier]


def check_request_lifecycle(binary, directory):
    uri = (Path(directory) / "lifecycle.jiang").as_uri()
    original = "Int value() { 1 }\nInt main() { value() }\n"
    reopened = "Int revised() { 1 }\nInt main() { revised() }\n"

    def open_document(text):
        return {"jsonrpc": "2.0", "method": "textDocument/didOpen",
                "params": {"textDocument": {"uri": uri, "languageId": "jiang",
                                            "version": 1, "text": text}}}

    def change_document(version, text):
        return {"jsonrpc": "2.0", "method": "textDocument/didChange",
                "params": {"textDocument": {"uri": uri, "version": version},
                           "contentChanges": [{"text": text}]}}

    def request(identifier, method):
        return {"jsonrpc": "2.0", "id": identifier, "method": method,
                "params": {"textDocument": {"uri": uri},
                           "position": {"line": 1, "character": 13}}}

    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        open_document(original),
        request(2, "textDocument/definition"),
        change_document(1, "Int stale() { 0 }\n"),
        request(3, "textDocument/definition"),
        {"jsonrpc": "2.0", "method": "textDocument/didClose",
         "params": {"textDocument": {"uri": uri}}},
        change_document(2, "Int closed() { 0 }\n"),
        request(4, "textDocument/definition"),
        request(5, "textDocument/hover"),
        request(6, "textDocument/completion"),
        open_document(reopened),
        request(7, "textDocument/definition"),
        request(8, "textDocument/definition"),
        {"jsonrpc": "2.0", "method": "$/cancelRequest", "params": {"id": 8}},
        request(9, "textDocument/definition"),
        {"jsonrpc": "2.0", "id": 10, "method": "shutdown"},
        request(11, "textDocument/definition"),
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    items = responses(process.stdout)
    by_id = {item["id"]: item for item in items if "id" in item}
    assert set(by_id) == {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}, items
    original_target = {"uri": uri,
                       "range": {"start": {"line": 0, "character": 4},
                                 "end": {"line": 0, "character": 9}}}
    reopened_target = {"uri": uri,
                       "range": {"start": {"line": 0, "character": 4},
                                 "end": {"line": 0, "character": 11}}}
    assert by_id[2]["result"] == original_target, by_id[2]
    assert by_id[3]["result"] == original_target, by_id[3]
    assert by_id[4]["result"] is None and by_id[5]["result"] is None
    assert by_id[6]["result"] == [], by_id[6]
    assert all(by_id[index]["result"] == reopened_target for index in (7, 8, 9)), by_id
    assert by_id[10]["result"] is None
    assert by_id[11]["error"]["code"] == -32002, by_id[11]
    diagnostics = [item["params"] for item in items
                   if item.get("method") == "textDocument/publishDiagnostics"]
    assert [(item["uri"], item.get("version")) for item in diagnostics] == [
        (uri, 1), (uri, None), (uri, 1),
    ], diagnostics


def check_frontend_and_save_diagnostics(binary, directory):
    root = Path(directory) / "staged diagnostics"
    root.mkdir()
    (root / "package.jiang").write_text(
        '#package { name = "lsp_stage"; root = "main.jiang"; }\n', encoding="utf-8")
    uri = (root / "main.jiang").as_uri()
    helper_uri = (root / "helper.jiang").as_uri()
    unrelated_uri = (Path(directory) / "staged unrelated.jiang").as_uri()
    header = "struct Value { Int value; }\n"
    invalid = (header + "Int main() { Value first = Value(value = 1); "
               "Value second = first; first.value + second.value }\n")
    valid = (header + "Int main() { Value first = Value(value = 1); "
             "Value second = first; second.value }\n")
    (root / "main.jiang").write_text(invalid, encoding="utf-8")
    (root / "helper.jiang").write_text("Int helper() { 0 }\n", encoding="utf-8")
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang",
                                     "version": 1, "text": invalid}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": helper_uri, "languageId": "jiang",
                                     "version": 1, "text": "Int helper() { 0 }\n"}}},
        {"jsonrpc": "2.0", "method": "textDocument/didSave",
         "params": {"textDocument": {"uri": helper_uri}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": unrelated_uri, "languageId": "jiang",
                                     "version": 1, "text": "Int unrelated() { 0 }\n"}}},
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": uri, "version": 2},
                    "contentChanges": [{"text": valid}]}},
        {"jsonrpc": "2.0", "id": 2, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    items = responses(process.stdout)
    diagnostics = [item["params"] for item in items
                   if item.get("method") == "textDocument/publishDiagnostics"]
    assert [(item["uri"], item["version"]) for item in diagnostics] == [
        (uri, 1), (helper_uri, 1), (uri, 1), (unrelated_uri, 1), (uri, 2),
    ], diagnostics
    assert diagnostics[0]["diagnostics"] == [], diagnostics[0]
    assert diagnostics[1]["diagnostics"] == [], diagnostics[1]
    assert any(item["code"] == "use_after_move" for item in diagnostics[2]["diagnostics"])
    assert diagnostics[3]["diagnostics"] == [], diagnostics[3]
    assert diagnostics[4]["diagnostics"] == [], diagnostics[4]


def check_dependency_roots(binary, directory):
    root = Path(directory) / "dependency roots"
    app = root / "app"
    dep = root / "dep"
    app.mkdir(parents=True)
    dep.mkdir()
    (app / "package.jiang").write_text(
        '#package { name = "lsp_root_app"; root = "main.jiang"; '
        'dependencies { dep = "../dep"; } }\n', encoding="utf-8")
    (dep / "package.jiang").write_text(
        '#package { name = "lsp_root_dep"; root = "lib.jiang"; }\n', encoding="utf-8")
    main = "import dep;\nInt main() { dep.answer() }\n"
    (app / "main.jiang").write_text(main, encoding="utf-8")
    (dep / "lib.jiang").write_text("public Int answer() { 1 }\n", encoding="utf-8")
    main_uri = (app / "main.jiang").as_uri()
    dep_uri = (dep / "lib.jiang").as_uri()
    other = "Int other() { 0 }\n"
    (app / "other.jiang").write_text(other, encoding="utf-8")
    other_uri = (app / "other.jiang").as_uri()
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": main_uri, "languageId": "jiang",
                                     "version": 1, "text": main}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": other_uri, "languageId": "jiang",
                                     "version": 1, "text": other}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": dep_uri, "languageId": "jiang",
                                     "version": 1, "text": "public Int wrong() { 1 }\n"}}},
        {"jsonrpc": "2.0", "method": "textDocument/didChange",
         "params": {"textDocument": {"uri": dep_uri, "version": 2},
                    "contentChanges": [{"text": "public Int answer() { 2 }\n"}]}},
        {"jsonrpc": "2.0", "id": 2, "method": "shutdown"},
        {"jsonrpc": "2.0", "method": "exit"},
    ]
    process = subprocess.run(
        [binary, "lsp"], input=b"".join(map(frame, messages)),
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
    )
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    assert not process.stderr, process.stderr.decode()
    diagnostics = [item["params"] for item in responses(process.stdout)
                   if item.get("method") == "textDocument/publishDiagnostics"]
    app_diagnostics = [item for item in diagnostics if item["uri"] == main_uri]
    assert [item["diagnostics"] == [] for item in app_diagnostics] == [True, False, True], diagnostics
    assert any(item["code"] == "unresolved_value" for item in app_diagnostics[1]["diagnostics"])
    other_diagnostics = [item for item in diagnostics if item["uri"] == other_uri]
    assert len(other_diagnostics) == 1 and other_diagnostics[0]["diagnostics"] == [], diagnostics
    dep_diagnostics = [item for item in diagnostics if item["uri"] == dep_uri]
    assert [item["version"] for item in dep_diagnostics] == [1, 2], diagnostics


def check_dialect_diagnostics(binary):
    """检查跨包方言的编辑恢复、编译期诊断和保存时的借用检查。"""
    fixtures = Path(__file__).resolve().parents[1] / "test/compiler/ir/framework"
    main = fixtures / "run/geometry_language/main.jiang"
    uri = main.as_uri()
    valid = main.read_text(encoding="utf-8")
    malformed = valid.replace("ref(), 1, 4))", "ref(), 1, 4)), 5", 1)
    conflict = (fixtures / "fail/geometry_borrow/main.jiang").read_text(encoding="utf-8")
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}},
        {"jsonrpc": "2.0", "method": "textDocument/didOpen",
         "params": {"textDocument": {"uri": uri, "languageId": "jiang", "version": 1, "text": valid}}},
    ]
    for version, text in enumerate((malformed, valid, conflict, valid), 2):
        messages.append({"jsonrpc": "2.0", "method": "textDocument/didChange",
                         "params": {"textDocument": {"uri": uri, "version": version},
                                    "contentChanges": [{"text": text}]}})
        if version >= 4:
            messages.append({"jsonrpc": "2.0", "method": "textDocument/didSave",
                             "params": {"textDocument": {"uri": uri}}})
    messages += [{"jsonrpc": "2.0", "id": 2, "method": "shutdown"},
                 {"jsonrpc": "2.0", "method": "exit"}]
    process = subprocess.run([binary, "lsp"], input=b"".join(map(frame, messages)),
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False)
    assert process.returncode == 0, (process.returncode, process.stderr.decode())
    diagnostics = [item["params"] for item in responses(process.stdout)
                   if item.get("method") == "textDocument/publishDiagnostics" and item["params"]["uri"] == uri]
    assert [item["version"] for item in diagnostics] == [1, 2, 3, 4, 4, 5], diagnostics
    assert all(not diagnostics[i]["diagnostics"] for i in (0, 2, 3, 5)), diagnostics
    syntax = diagnostics[1]["diagnostics"]
    assert [item["code"] for item in syntax] == ["custom_syntax_error"], syntax
    assert syntax[0]["range"]["start"] == {"line": 14, "character": malformed.splitlines()[14].index(", 5")}, syntax
    assert any(item["code"] == "mutable_borrow_conflict" and
               item["range"]["start"] == {"line": 18, "character": conflict.splitlines()[18].index("update(")}
               for item in diagnostics[4]["diagnostics"]), diagnostics


def main():
    binary = sys.argv[1]
    with tempfile.TemporaryDirectory(prefix="jiang lsp ") as directory:
        uri = (Path(directory) / "main.jiang").as_uri()
        other_uri = (Path(directory) / "other.jiang").as_uri()
        messages = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"processId": None, "rootUri": None, "capabilities": {}}},
            {"jsonrpc": "2.0", "method": "initialized", "params": {}},
            {"jsonrpc": "2.0", "method": "textDocument/didOpen",
             "params": {"textDocument": {"uri": uri, "languageId": "jiang",
                                         "version": 1, "text": '// 😀\nInt main() { "😀" @ }'}}},
            {"jsonrpc": "2.0", "method": "textDocument/didOpen",
             "params": {"textDocument": {"uri": other_uri, "languageId": "jiang",
                                         "version": 1, "text": "#doc old\nInt other() {"}}},
            {"jsonrpc": "2.0", "method": "textDocument/didChange",
             "params": {"textDocument": {"uri": uri, "version": 1},
                        "contentChanges": [{"text": "Int main() { 0 }"}]}},
            {"jsonrpc": "2.0", "method": "textDocument/didChange",
             "params": {"textDocument": {"uri": uri, "version": 2},
                        "contentChanges": [{"text": "Int main() { 0 }"}]}},
            {"jsonrpc": "2.0", "method": "textDocument/didClose",
             "params": {"textDocument": {"uri": uri}}},
            {"jsonrpc": "2.0", "id": "missing", "method": "unknown/request", "params": {}},
            {"jsonrpc": "2.0", "id": 2, "method": "shutdown"},
            {"jsonrpc": "2.0", "method": "exit"},
        ]
        process = subprocess.run(
            [binary, "lsp"], input=b"".join(map(frame, messages)),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, check=False,
        )
        assert process.returncode == 0, (process.returncode, process.stderr.decode())
        assert not process.stderr, process.stderr.decode()
        items = responses(process.stdout)
        assert len(items) == 7, items
        version_line = subprocess.check_output([binary, "--version"], text=True, timeout=10).splitlines()[0]
        assert version_line.startswith("jiang "), version_line
        assert items[0]["result"]["serverInfo"] == {"name": "Jiang", "version": version_line.split(" ", 1)[1]}
        capabilities = items[0]["result"]["capabilities"]
        assert capabilities["positionEncoding"] == "utf-16"
        assert capabilities["textDocumentSync"] == {"openClose": True, "change": 1,
                                                     "save": True}
        first = items[1]["params"]
        assert first["uri"] == uri and first["version"] == 1
        assert len(first["diagnostics"]) > 0, first
        assert first["diagnostics"][0]["range"]["start"]["line"] == 1
        assert first["diagnostics"][0]["range"]["start"]["character"] == 18
        other = items[2]["params"]
        assert other["uri"] == other_uri and other["version"] == 1
        assert len(other["diagnostics"]) > 0, other
        assert all(diagnostic["message"] for diagnostic in other["diagnostics"]), other
        assert any(diagnostic["code"] == "doc_requires_block" for diagnostic in other["diagnostics"]), other
        second = items[3]["params"]
        assert second["version"] == 2 and second["diagnostics"] == [], second
        assert second["uri"] == uri
        closed = items[4]["params"]
        assert closed["uri"] == uri and closed["diagnostics"] == []
        assert items[5]["id"] == "missing" and items[5]["error"]["code"] == -32601
        assert items[6] == {"jsonrpc": "2.0", "id": 2, "result": None}
        check_overlay_restore(binary, directory)
        check_package_documents(binary, directory)
        check_broken_package(binary, directory)
        check_semantics(binary, directory)
        check_import_file_definitions(binary, directory)
        check_directory_modules(binary, directory)
        check_method_definitions(binary, directory)
        check_compiler_source_definitions(binary)
        check_definition_reuse(binary, directory)
        check_completion(binary, directory)
        check_lexical_completion(binary, directory)
        check_dot_completion(binary, directory)
        check_completion_cache_invalidation(binary, directory)
        check_extension_completion(binary, directory)
        check_hover_documentation(binary, directory)
        check_imported_hover_documentation(binary, directory)
        check_request_lifecycle(binary, directory)
        check_frontend_and_save_diagnostics(binary, directory)
        check_dialect_diagnostics(binary)
        check_dependency_roots(binary, directory)
    print("PASS jiang lsp smoke")


if __name__ == "__main__":
    main()
