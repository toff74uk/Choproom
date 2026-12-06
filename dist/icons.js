const paths={
 studio:'M3 5h18v14H3z M7 14l3-5 3 6 3-4 2 1',
 stack:'M3 7l9-4 9 4-9 4z M3 12l9 4 9-4 M3 17l9 4 9-4',
 save:'M4 3h13l4 4v14H3V3z M7 3v6h9V3 M7 21v-8h10v8',
 upload:'M12 15V3 M7 8l5-5 5 5 M4 15v5h16v-5',
 stop:'M6 6h12v12H6z',
 pads:'M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z',
 wave:'M2 10v4 M6 7v10 M10 3v18 M14 6v12 M18 9v6 M22 10v4',
 audio:'M5 2h9l5 5v15H5z M14 2v6h5 M8 14v2 M11 12v6 M14 13v4 M17 14v2',
 folder:'M3 6h7l2 2h9v12H3z M3 10h18',
 play:'M7 4l13 8-13 8z',
 cut:'M7 12l13-9 M7 12l13 9 M4.5 13a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7z M4.5 4a3.5 3.5 0 1 0 0 7 3.5 3.5 0 0 0 0-7z',
 sliders:'M4 6h6m4 0h6 M4 12h10m4 0h2 M4 18h2m4 0h10 M10 3v6 M16 9v6 M8 15v6',
 plus:'M12 5v14 M5 12h14',close:'M5 5l14 14 M19 5L5 19',down:'M6 9l6 6 6-6',
 keyboard:'M2 5h20v14H2z M5 9h1m3 0h1m3 0h1m3 0h1 M5 12h1m3 0h1m3 0h1m3 0h1 M8 16h8',
 compress:'M3 19l6-7 4-5 8-3 M3 20h18 M4 6h4 M6 4v4',
 filter:'M2 7h8c5 0 6 10 12 10 M2 19h20',
 reverb:'M3 8v8 M7 3v18 M11 6v13 M15 8v9 M19 10v5 M22 11v2',
 delay:'M3 5v14 M8 7v12 M13 10v9 M18 13v6 M22 16v3',
 drive:'M2 13h4l2-8h5l2 14h4l2-8',crush:'M2 18h5v-5h5V8h6V4h4',
 trash:'M4 6h16 M9 6V3h6v3 M6 6l1 15h10l1-15',
 download:'M12 3v12 M7 10l5 5 5-5 M4 16v5h16v-5'
};
export function icon(name){return '<svg aria-hidden="true" viewBox="0 0 24 24" fill="'+(['play','stop'].includes(name)?'currentColor':'none')+'" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="'+(paths[name]||paths.wave)+'"/></svg>'}
