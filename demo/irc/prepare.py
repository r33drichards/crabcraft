from pathlib import Path
import subprocess
import sys

# Read only the pinned revision. Local checkout changes are left alone.
revision = "5d28cc2f527080e07efffe40fa0ad1853f96eee8"
def read(file):
    return subprocess.check_output(
        ["git", "-C", sys.argv[1], "show", revision + ":" + file], text=True
    )
def section(file,start,end):
    s=read(file)
    return s[s.index(start):s.index(end,s.index(start))]
# Keep original copyright headers. Omit the unused TCP port parser.
h=read('include/hashcomp.h').split('/** The portparser')[0]
h=h.replace('#include "inspircd.h"', '#include <string>\n#include <string_view>\n#include <algorithm>\n#define CoreExport').replace('#include "convto.h"', 'template<class T> T ConvToNum(const std::string&);')
cpp=read('src/hashcomp.cpp').split('irc::portparser::portparser')[0].replace('#include "inspircd.h"', '')
out=h+'\n}\n'+cpp+'\nconst unsigned char* national_case_insensitive_map = ascii_case_insensitive_map;\n'
for file,name in [('helperfuncs','InspIRCd::DefaultIsNick'),('helperfuncs','InspIRCd::DefaultIsUser'),('channelmanager','ChannelManager::DefaultIsChannel')]:
    path='src/'+file+'.cpp'
    out+=read(path).split('*/',1)[0]+'*/\n'
    out+=section(path,'bool '+name,'\n}').replace(name,name.split('::')[1]).replace('ServerInstance->Config->Limits.MaxNick','30').replace('ServerInstance->Config->Limits.MaxUser','12').replace('ServerInstance->Config->Limits.MaxChannel','64').replace('!ServerInstance->Channels.IsPrefix(channel[0])',"channel[0] != '#'").replace('insp::iterator_range(channel.begin() + 1, channel.end())','channel.substr(1)')+'\n}\n'
schema = Path("irc.json").read_text().strip()
Path("build/schema.inc").write_text('R"json(' + schema + ')json"')
# Use the non-tag path of RFCSerializer::Parse. Strip server logging and penalties.
path='src/coremods/core_serialize_rfc.cpp'
parser=read(path).split('*/',1)[0]+'*/\n'
parser+='''struct Parsed { std::string cmd; std::vector<std::string> params; };
static bool parse(const std::string& line, Parsed& parseoutput) {
'''
parser+=section(path,'\tsize_t start = line.find_first_not_of','\t// Work out how long')
parser+='''    if (line[start]=='@') return false;
    size_t maxline = 510 - start;
'''
parser+=section(path,'\tirc::tokenstream tokens','\tif (token[0] == \'@\')')
parser+=section(path,'\tif (token[0] == \':\')','\nnamespace')
parser='\n'.join(x for x in parser.splitlines() if not any(y in x for y in ('CommandFloodPenalty','Discourage','Logs.RawIO')))
Path('build/subset.hpp').write_text(out+parser+'\n')
