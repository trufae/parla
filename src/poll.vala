/* Digues Poll v1. The archive is only an attachment. Native rendering reads
 * plain data from the same ordered status updates as the Webxdc app. */
namespace Dc {
    internal class PollDraft {
        public const string FILE_NAME = "digues-poll-1.0.0.xdc";
        public const string SOURCE = "https://digues.me/apps/poll";
        public const int MAX_OPTIONS = 10;

        public string question = "";
        public string[] options = {};
        public bool anonymous = true;
        public bool multiple;
        public bool quiz;
        public int correct = -1;
        public string explanation = "";

        public bool valid () {
            if (question.strip () == "" || options.length < 2 || options.length > MAX_OPTIONS)
                return false;
            foreach (var option in options) {
                if (option.strip () == "") return false;
            }
            return !quiz || (correct >= 0 && correct < options.length);
        }

        public string create_update (string creator) {
            return_val_if_fail (valid (), "");
            var payload = PollState.payload ("create");
            var opts = new Json.Array ();
            for (int i = 0; i < options.length; i++) {
                var opt = new Json.Object ();
                opt.set_string_member ("id", "o%d".printf (i + 1));
                opt.set_string_member ("text", options[i].strip ());
                opts.add_object_element (opt);
            }
            payload.set_string_member ("q", question.strip ());
            payload.set_array_member ("opts", opts);
            payload.set_boolean_member ("anon", anonymous);
            payload.set_boolean_member ("multi", multiple && !quiz);
            payload.set_boolean_member ("quiz", quiz);
            payload.set_string_member ("creator", creator);
            if (quiz) {
                payload.set_string_member ("correct", "o%d".printf (correct + 1));
                if (explanation.strip () != "")
                    payload.set_string_member ("exp", explanation.strip ());
            }
            return PollState.envelope (payload, quiz, 0, false, question.strip ());
        }
    }

    internal class PollState {
        public string question = "";
        public string[] options = {};
        private string[] ids = {};
        public bool anonymous;
        public bool multiple;
        public bool quiz;
        public int correct = -1;
        public string explanation = "";
        public string creator = "";
        public bool closed;
        public int64 serial;

        /* One bit per option. A repeated id in an update contributes once. */
        private HashTable<string, int> votes = new HashTable<string, int> (str_hash, str_equal);
        private HashTable<string, string> names = new HashTable<string, string> (str_hash, str_equal);
        public uint total { get { return votes.size (); } }
        public bool ready { get { return options.length >= 2; } }

        public int selection (string voter) {
            return votes.lookup (voter);
        }

        public uint count (int index) {
            uint result = 0;
            foreach (var mask in votes.get_values ()) {
                if ((mask & (1 << index)) != 0) result++;
            }
            return result;
        }

        public string[] voters (int index) {
            if (anonymous) return {};
            var result = new GenericArray<string> ();
            votes.foreach ((voter, mask) => {
                if ((mask & (1 << index)) != 0)
                    result.add (names.lookup (voter) ?? voter);
            });
            result.sort ((a, b) => a.collate (b));
            return result.steal ();
        }

        /* Status payloads are supplied by other participants. Check types
           before using json-glib's typed accessors, including array items. */
        private static string text (Json.Object obj, string key) {
            var n = obj.get_member (key);
            return n != null && n.get_value_type () == typeof (string) ? n.get_string () : "";
        }

        private static Json.Array? items (Json.Object obj, string key) {
            var n = obj.get_member (key);
            return n != null && n.get_node_type () == Json.NodeType.ARRAY ? n.get_array () : null;
        }

        private static bool flag (Json.Object obj, string key, bool fallback = false) {
            var n = obj.get_member (key);
            return n != null && n.get_value_type () == typeof (bool) ? n.get_boolean () : fallback;
        }

        private static int64 number (Json.Object obj, string key) {
            var n = obj.get_member (key);
            return n != null && n.get_value_type () == typeof (int64) ? n.get_int () : 0;
        }

        public bool apply_updates (string json) throws Error {
            var parser = new Json.Parser ();
            parser.load_from_data (json);
            var root = parser.get_root ();
            if (root == null || root.get_node_type () != Json.NodeType.ARRAY) return false;
            bool changed = false;
            var updates = root.get_array ();
            for (uint i = 0; i < updates.get_length (); i++) {
                var node = updates.get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT) continue;
                var entry = node.get_object ();
                int64 next = number (entry, "serial");
                if (next > 0 && next <= serial) continue;
                if (next > serial) serial = next;
                var p = json_obj (entry, "payload");
                if (p == null || number (p, "v") != 1 || closed) continue;
                if (apply (p)) changed = true;
            }
            return changed;
        }

        private bool apply (Json.Object p) {
            string type = text (p, "t");
            if (!ready) return type == "create" && create (p);
            if (type == "close") {
                if (creator != "" && text (p, "by") != creator) return false;
                closed = true;
                return true;
            }
            string voter = text (p, "voter");
            if (voter == "") return false;
            if (type == "retract") {
                if (quiz) return false;
                names.remove (voter);
                return votes.remove (voter);
            }
            if (type != "vote" || (quiz && votes.contains (voter))) return false;
            var choices = items (p, "ids");
            if (choices == null) return false;
            int mask = 0;
            for (uint i = 0; i < choices.get_length (); i++) {
                var choice = choices.get_element (i);
                if (choice.get_value_type () != typeof (string)) continue;
                for (int j = 0; j < ids.length; j++) {
                    if (choice.get_string () == ids[j]) mask |= 1 << j;
                }
                if (!multiple && mask != 0) break;
            }
            if (mask == 0) return false;
            votes.insert (voter, mask);
            if (!anonymous) {
                string name = text (p, "name").strip ();
                if (name != "") names.insert (voter, name);
            }
            return true;
        }

        private bool create (Json.Object p) {
            string q = text (p, "q").strip ();
            var opts = items (p, "opts");
            if (q == "" || opts == null || opts.get_length () > PollDraft.MAX_OPTIONS) return false;
            string[] keys = {};
            string[] labels = {};
            foreach (var node in opts.get_elements ()) {
                if (node.get_node_type () != Json.NodeType.OBJECT) continue;
                var opt = node.get_object ();
                string id = text (opt, "id");
                string label = text (opt, "text").strip ();
                if (id == "" || label == "") continue;
                if (id in keys) return false;
                keys += id;
                labels += label;
            }
            if (keys.length < 2) return false;
            bool is_quiz = flag (p, "quiz");
            if (is_quiz) {
                string answer = text (p, "correct");
                for (int i = 0; i < keys.length; i++) {
                    if (keys[i] == answer) correct = i;
                }
                if (correct < 0) return false;
                explanation = text (p, "exp").strip ();
            }
            question = q;
            ids = keys;
            options = labels;
            anonymous = flag (p, "anon", true);
            quiz = is_quiz;
            multiple = !quiz && flag (p, "multi");
            creator = text (p, "creator");
            return true;
        }

        internal static Json.Object payload (string type) {
            var p = new Json.Object ();
            p.set_int_member ("v", 1);
            p.set_string_member ("t", type);
            return p;
        }

        /* The shared document and summary are part of the wire format. */
        internal static string envelope (Json.Object p, bool quiz, uint total,
                                         bool closed, string? document = null) {
            var obj = new Json.Object ();
            obj.set_object_member ("payload", p);
            if (document != null) obj.set_string_member ("document", document);
            string noun = quiz ? (total == 1 ? "answer" : "answers") : (total == 1 ? "vote" : "votes");
            string summary = "%u %s".printf (total, noun);
            if (closed) summary = total == 0 ? "Final results" : "Final results · " + summary;
            obj.set_string_member ("summary", summary);
            return Json.to_string (new Json.Node (Json.NodeType.OBJECT).init_object (obj), false);
        }

        public string? vote_update (string voter, string? name, int mask) {
            if (!ready || closed || voter == "" || selection (voter) != 0) return null;
            var choices = new Json.Array ();
            for (int i = 0; i < ids.length; i++) {
                if ((mask & (1 << i)) != 0) choices.add_string_element (ids[i]);
            }
            if (choices.get_length () == 0 || (!multiple && choices.get_length () > 1)) return null;
            var p = payload ("vote");
            p.set_string_member ("voter", voter);
            if (!anonymous) p.set_string_member ("name", name == null || name == "" ? voter : name);
            p.set_array_member ("ids", choices);
            return envelope (p, quiz, total + 1, false);
        }

        public string? retract_update (string voter) {
            if (closed || quiz || selection (voter) == 0) return null;
            var p = payload ("retract");
            p.set_string_member ("voter", voter);
            return envelope (p, quiz, total - 1, false);
        }

        public bool can_close (string addr, bool sender) {
            return ready && !closed && (creator == "" ? sender : creator == addr);
        }

        public string? close_update (string addr, bool sender) {
            if (!can_close (addr, sender)) return null;
            var p = payload ("close");
            p.set_string_member ("by", addr);
            return envelope (p, quiz, total, true);
        }
    }
}
