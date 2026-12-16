import { Table as AntTable, type TableProps } from 'antd';
import { GridThemeBoundary, GridThemeButton } from './GridTheme';

function GridTable<Row extends object>({ themeControl = true, ...props }: TableProps<Row> & { themeControl?: boolean }) {
    if (!themeControl) return <AntTable<Row> {...props} />;

    return (
        <GridThemeBoundary>
            <div style={{ marginBlockEnd: 8 }}><GridThemeButton /></div>
            <AntTable<Row> {...props} />
        </GridThemeBoundary>
    );
}

GridTable.Summary = AntTable.Summary;

export default GridTable;
