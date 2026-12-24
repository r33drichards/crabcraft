// GPL-2.0-only. Minimal CrabCraft adapter. Trusted local tests only.
#include "crab.hpp"
#include "subset.hpp"
#include <deque>
using namespace std;
using Reply = crab::Res<vector<uint8_t>>;
namespace crab {
string_view SchemaJson() {
    return
#include "schema.inc"
    ;
}
}
struct Client {
    string nick, user, room;
    deque<string> inbox;
    bool closed=false;
    bool ready() const { return !nick.empty() && !user.empty(); }
    string prefix() const { return ":" + nick + "!" + user + "@crab "; }
    void push(string msg) {
        if (inbox.size() >= 16) inbox.pop_front();
        inbox.push_back(std::move(msg));
    }
};
static map<uint32_t, Client> clients;
static uint32_t nextid = 1;
static Reply connectGuest(crab::Decoder& d) {
    if (!d.Finish("params").empty() || clients.size() >= 16 || !nextid)
        return Reply::fail("invalid request or server full");
    vector<uint8_t> out;
    clients[nextid];
    crab::EncodeU32(out, nextid++);
    return {std::move(out), {}};
}
static void command(Client& c, const string& line) {
    Parsed parsed;
    if (!parse(line,parsed)) return;
    const auto& cmd=parsed.cmd;
    string arg=parsed.params.empty() ? "" : parsed.params[0];
    string body=parsed.params.size()<2 ? "" : parsed.params[1];
    auto is = [&](const char* s){return irc::equals(cmd,s);};
    auto broadcast = [&](const string& msg){
        for (auto& [id,p] : clients)
            if (!c.room.empty() && irc::equals(p.room,c.room)) p.push(c.prefix()+msg);
    };
    if (is("PING")) return c.push(":crab PONG :"+arg);
    if (is("QUIT")) { broadcast("QUIT :"+arg); c.closed=true; return; }
    if (is("NICK") || is("USER")) {
        bool registered = c.ready();
        if (is("NICK")) {
            if (!DefaultIsNick(arg)) return c.push(":crab 432 * :Invalid nickname");
            for (auto& [id,p] : clients)
                if (&p != &c && irc::equals(p.nick,arg)) return c.push(":crab 433 * :Nickname in use");
            broadcast("NICK :"+arg);
            c.nick=arg;
        } else {
            if (!c.user.empty() || !DefaultIsUser(arg)) return c.push(":crab 461 * USER :Invalid USER");
            c.user=arg;
        }
        if (!registered && c.ready()) c.push(":crab 001 "+c.nick+" :Welcome to CrabCraft");
        return;
    }
    if (!c.ready()) return c.push(":crab 451 * :Register first");
    if (is("JOIN")) {
        if (!DefaultIsChannel(arg)) return c.push(":crab 403 "+c.nick+" :Invalid channel");
        if (!c.room.empty()) return c.push(":crab 405 "+c.nick+" :PART first");
        c.room=arg;
        broadcast("JOIN "+arg);
    }
    if (is("JOIN") || is("NAMES") || is("PART")) {
        if (c.room.empty() || (!arg.empty() && !irc::equals(c.room,arg)))
            return c.push(":crab 442 "+c.nick+" :Not on channel");
        if (is("PART")) {
            broadcast("PART "+c.room);
            c.room.clear();
            return;
        }
        string names;
        for (auto& [id,p] : clients)
            if (irc::equals(p.room,c.room)) names+=(names.empty()?"":" ")+p.nick;
        c.push(":crab 353 "+c.nick+" = "+c.room+" :"+names);
        return c.push(":crab 366 "+c.nick+" "+c.room+" :End of NAMES");
    }
    if (is("PRIVMSG") && !body.empty() && !arg.empty()) {
        bool room=arg.front()=='#';
        if (room && !irc::equals(c.room,arg)) return c.push(":crab 404 "+c.nick+" :Cannot send");
        bool found=room;
        for (auto& [id,p] : clients) {
            if (room ? (&p!=&c && irc::equals(p.room,arg)) : (p.ready() && irc::equals(p.nick,arg))) {
                p.push(c.prefix()+"PRIVMSG "+arg+" :"+body);
                found=true;
            }
        }
        if (!found) c.push(":crab 401 "+c.nick+" :No such nick");
        return;
    }
    c.push(":crab 421 "+c.nick+" :Unsupported command or parameters");
}
static Reply exchangeGuest(crab::Decoder& d) {
    auto id=d.U32();
    auto line=d.String();
    if (!id.ok() || !line.ok() || !d.Finish("params").empty() || line.val.size()>510 ||
        line.val.find_first_of("\r\n\0",0,3)!=string::npos) return Reply::fail("bad input");
    auto it=clients.find(id.val);
    if (it==clients.end()) return Reply::fail("unknown session");
    auto& c=it->second;
    if (!line.val.empty()) command(c,line.val);
    string result;
    for (const auto& msg:c.inbox) result+=msg+"\r\n";
    c.inbox.clear();
    if (c.closed) clients.erase(it);
    vector<uint8_t> out;
    crab::EncodeString(out,result);
    return {std::move(out),{}};
}
static bool reg1=crab::RegisterHandler("crab:irc/server@0.1.0#connect",connectGuest);
static bool reg2=crab::RegisterHandler("crab:irc/server@0.1.0#exchange",exchangeGuest);
